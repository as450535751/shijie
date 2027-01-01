package core

import (
	"context"
	"encoding/base64"
	"encoding/binary"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

const (
	dnsAlternateSubnet  = "8.8.8.0/24"
	dnsCacheLimit       = 256
	dnsTypeHTTPS        = 65
	echMinCacheTTL      = 60 * time.Second
	echMaxCacheTTL      = time.Hour
	echNegativeCacheTTL = 5 * time.Minute
	echDOHTimeout       = 5 * time.Second
)

type dnsCacheEntry struct {
	addresses []string
	expires   time.Time
}

type echCacheEntry struct {
	config  []byte
	expires time.Time
}

func (entry dnsCacheEntry) expiresAt() time.Time { return entry.expires }
func (entry echCacheEntry) expiresAt() time.Time { return entry.expires }

type dnsPersistEntry struct {
	Addresses []string  `json:"addresses"`
	Expires   time.Time `json:"expires"`
}

func (resolver *dnsResolver) snapshot() map[string]dnsPersistEntry {
	resolver.mu.Lock()
	defer resolver.mu.Unlock()
	out := make(map[string]dnsPersistEntry, len(resolver.cache))
	now := time.Now()
	for key, entry := range resolver.cache {
		if now.Before(entry.expires) {
			out[key] = dnsPersistEntry{Addresses: append([]string(nil), entry.addresses...), Expires: entry.expires}
		}
	}
	return out
}

func (resolver *dnsResolver) restore(entries map[string]dnsPersistEntry) {
	resolver.mu.Lock()
	defer resolver.mu.Unlock()
	now := time.Now()
	for key, entry := range entries {
		if len(resolver.cache) >= dnsCacheLimit {
			break
		}
		baseKey, ipv6 := strings.CutSuffix(key, "|AAAA")
		if strings.Count(baseKey, "|") != 2 || !now.Before(entry.Expires) {
			continue
		}
		addresses, err := parseCDNAddresses(entry.Addresses, ipv6)
		if err != nil {
			continue
		}
		resolver.cache[key] = dnsCacheEntry{addresses: addresses, expires: entry.Expires}
	}
}

type dnsLookup[T any] struct {
	done     chan struct{}
	cancel   context.CancelFunc
	entry    T
	err      error
	canceled bool
}

type dnsFlights[T interface{ expiresAt() time.Time }] map[string]*dnsLookup[T]

type dnsResolver struct {
	client       *http.Client
	mu           sync.Mutex
	cache        map[string]dnsCacheEntry
	inFlight     dnsFlights[dnsCacheEntry]
	echCache     map[string]echCacheEntry
	echInFlight  dnsFlights[echCacheEntry]
	endpoints    []string
	generation   atomic.Uint64
	preferredIdx int
}

func newDNSResolver(transport *http.Transport) *dnsResolver {
	lookupTransport := transport.Clone()
	lookupTransport.TLSClientConfig = nil
	lookupTransport.ResponseHeaderTimeout = 4 * time.Second
	return &dnsResolver{
		client: &http.Client{Transport: lookupTransport, Timeout: 4 * time.Second},
		cache:  map[string]dnsCacheEntry{}, inFlight: dnsFlights[dnsCacheEntry]{},
		echCache: map[string]echCacheEntry{}, echInFlight: dnsFlights[echCacheEntry]{},
		endpoints: []string{
			"https://dns.alidns.com/resolve",
			"https://223.5.5.5/resolve",
			"https://dns.google/resolve",
			"https://8.8.8.8/resolve",
		},
	}
}

func (resolver *dnsResolver) reset() {
	if resolver == nil {
		return
	}
	resolver.mu.Lock()
	resolver.generation.Add(1)
	resolver.preferredIdx = 0
	clear(resolver.cache)
	clear(resolver.echCache)
	resolver.inFlight.cancelAll()
	resolver.echInFlight.cancelAll()
	resolver.mu.Unlock()
	if resolver.client != nil {
		resolver.client.CloseIdleConnections()
	}
}

func (flights dnsFlights[T]) cancelAll() {
	for _, pending := range flights {
		pending.cancel()
	}
	clear(flights)
}

func (resolver *dnsResolver) lookupEntry(ctx context.Context, host, subnet string) (dnsCacheEntry, error) {
	entry, _, err := resolver.lookup(ctx, host, subnet, "A", resolver.generation.Load())
	return entry, err
}

func dnsCacheKey(ctx context.Context, host, subnet, kind string) string {
	host = strings.TrimSuffix(strings.ToLower(host), ".")
	key := dnsGroup(ctx, host) + "|" + host + "|" + subnet
	if kind != "A" {
		key += "|" + kind
	}
	return key
}

func (resolver *dnsResolver) lookup(ctx context.Context, host, subnet, kind string, generation uint64) (dnsCacheEntry, bool, error) {
	host = strings.TrimSuffix(strings.ToLower(host), ".")
	key := dnsCacheKey(ctx, host, subnet, kind)
	return resolver.inFlight.resolve(ctx, resolver, generation, key, resolver.cache, func(ctx context.Context, start int) (dnsCacheEntry, int, error) {
		return resolver.query(ctx, host, subnet, kind, start)
	})
}

func storeDNSRecord[T any](cache map[string]T, key string, entry T) {
	if _, found := cache[key]; !found && len(cache) >= dnsCacheLimit {
		for old := range cache {
			delete(cache, old)
			break
		}
	}
	cache[key] = entry
}

func (flights dnsFlights[T]) resolve(ctx context.Context, resolver *dnsResolver, generation uint64, key string, cache map[string]T, query func(context.Context, int) (T, int, error)) (T, bool, error) {
	var zero T
	for {
		if err := ctx.Err(); err != nil {
			return zero, false, err
		}
		resolver.mu.Lock()
		if generation != resolver.generation.Load() {
			resolver.mu.Unlock()
			return zero, false, errNetworkChanged
		}
		if entry, found := cache[key]; found {
			if time.Now().Before(entry.expiresAt()) {
				resolver.mu.Unlock()
				return entry, true, nil
			}
			delete(cache, key)
		}
		if current := flights[key]; current != nil {
			resolver.mu.Unlock()
			select {
			case <-current.done:
				if generation != resolver.generation.Load() {
					return zero, false, errNetworkChanged
				}
				if current.canceled {
					continue
				}
				if err := ctx.Err(); err != nil {
					return zero, false, err
				}
				return current.entry, false, current.err
			case <-ctx.Done():
				return zero, false, ctx.Err()
			}
		}
		work, cancel := context.WithCancel(ctx)
		pending := &dnsLookup[T]{done: make(chan struct{}), cancel: cancel}
		flights[key] = pending
		start := resolver.preferredIdx
		resolver.mu.Unlock()

		entry, idx, err := query(work, start)
		cancel()
		resolver.mu.Lock()
		if flights[key] != pending {
			entry, err = zero, errNetworkChanged
		} else {
			delete(flights, key)
			if ctx.Err() != nil {
				pending.canceled = true
				entry, err = zero, ctx.Err()
			} else if err == nil {
				storeDNSRecord(cache, key, entry)
				resolver.preferredIdx = idx
			}
		}
		pending.entry, pending.err = entry, err
		close(pending.done)
		resolver.mu.Unlock()
		return entry, false, err
	}
}

func (resolver *dnsResolver) discard(ctx context.Context, host, subnet, kind string, entry dnsCacheEntry, generation uint64) {
	key := dnsCacheKey(ctx, host, subnet, kind)
	resolver.mu.Lock()
	if cached, ok := resolver.cache[key]; ok && cached.expires == entry.expires && generation == resolver.generation.Load() {
		delete(resolver.cache, key)
	}
	resolver.mu.Unlock()
}

func isPublicDNSName(host string) bool {
	host = strings.TrimSuffix(strings.ToLower(host), ".")
	return strings.Contains(host, ".") && net.ParseIP(host) == nil &&
		!strings.HasSuffix(host, ".local") && !strings.HasSuffix(host, ".lan") &&
		!strings.HasSuffix(host, ".internal") && !strings.HasSuffix(host, ".home.arpa") &&
		!strings.HasSuffix(host, ".localhost")
}

func dnsGroup(ctx context.Context, host string) string {
	source, _ := ctx.Value(proxySourceKey{}).(string)
	switch strings.ToLower(proxyGroup(source)) {
	case "cn", "domestic", "国内":
		return "cn"
	case "global", "overseas", "international", "境外", "海外":
		return "global"
	}
	host = strings.TrimSuffix(strings.ToLower(host), ".")
	for _, suffix := range []string{"cn", "bilibili.com", "bilivideo.com", "biliapi.net", "qq.com", "douyin.com", "douyucdn.cn", "huya.com", "douyu.com", "kuaishou.com", "iqiyi.com", "youku.com"} {
		if host == suffix || strings.HasSuffix(host, "."+suffix) {
			return "cn"
		}
	}
	return "mixed"
}

func (resolver *dnsResolver) query(ctx context.Context, host, subnet, kind string, start int) (dnsCacheEntry, int, error) {
	endpoints := resolver.dohEndpoints(dnsGroup(ctx, host))
	return raceDoH(ctx, endpoints, start, errors.New("DoH 未返回公网地址"), func(ctx context.Context, endpoint string) (dnsCacheEntry, error) {
		return resolver.queryEndpoint(ctx, endpoint, host, subnet, kind)
	})
}

func (resolver *dnsResolver) dohEndpoints(group string) []string {
	if resolver.endpoints != nil {
		return resolver.endpoints
	}
	const ali = "https://dns.alidns.com/resolve"
	const google = "https://dns.google/resolve"
	switch group {
	case "cn":
		return []string{ali, "https://doh.pub/dns-query"}
	case "global":
		return []string{google, "https://cloudflare-dns.com/dns-query"}
	default:
		return []string{ali, google}
	}
}

func (resolver *dnsResolver) lookupECH(ctx context.Context, host string) ([]byte, error) {
	host = strings.TrimSuffix(strings.ToLower(host), ".")
	if !isPublicDNSName(host) {
		return nil, nil
	}
	group := dnsGroup(ctx, host)
	cacheKey := group + "|" + host
	entry, _, err := resolver.echInFlight.resolve(ctx, resolver, resolver.generation.Load(), cacheKey, resolver.echCache, func(ctx context.Context, start int) (echCacheEntry, int, error) {
		lookup, cancel := context.WithTimeout(ctx, echDOHTimeout)
		defer cancel()
		return resolver.queryECH(lookup, host, group, start)
	})
	if err != nil {
		return nil, err
	}
	return append([]byte(nil), entry.config...), nil
}

func (resolver *dnsResolver) storeECH(ctx context.Context, host string, config []byte, ttl time.Duration) {
	resolver.storeECHForNetwork(ctx, host, config, ttl, resolver.generation.Load())
}

func (resolver *dnsResolver) storeECHForNetwork(ctx context.Context, host string, config []byte, ttl time.Duration, generation uint64) bool {
	host = strings.TrimSuffix(strings.ToLower(host), ".")
	if !isPublicDNSName(host) || !validECHConfigList(config) {
		return false
	}
	if ttl < echMinCacheTTL {
		ttl = echMinCacheTTL
	}
	if ttl > echMaxCacheTTL {
		ttl = echMaxCacheTTL
	}
	cacheKey := dnsGroup(ctx, host) + "|" + host
	resolver.mu.Lock()
	defer resolver.mu.Unlock()
	if generation != resolver.generation.Load() {
		return false
	}
	storeDNSRecord(resolver.echCache, cacheKey, echCacheEntry{config: append([]byte(nil), config...), expires: time.Now().Add(ttl)})
	return true
}

func (resolver *dnsResolver) queryECH(ctx context.Context, host, group string, start int) (echCacheEntry, int, error) {
	endpoints := resolver.dohEndpoints(group)
	return raceDoH(ctx, endpoints, start, errors.New("DoH 未返回有效 HTTPS 记录"), func(ctx context.Context, endpoint string) (echCacheEntry, error) {
		return resolver.queryECHEndpoint(ctx, endpoint, host)
	})
}

func raceDoH[T any](ctx context.Context, endpoints []string, startIdx int, emptyErr error, call func(context.Context, string) (T, error)) (T, int, error) {
	var zero T
	count := len(endpoints)
	if count == 0 {
		return zero, 0, emptyErr
	}
	if startIdx < 0 || startIdx >= count {
		startIdx = 0
	}
	type outcome struct {
		idx   int
		value T
		err   error
	}
	raceCtx, cancel := context.WithCancel(ctx)
	defer cancel()
	results := make(chan outcome, count)
	launched, running := 0, 0
	const stagger = 350 * time.Millisecond
	timer := time.NewTimer(stagger)
	defer timer.Stop()
	launch := func() {
		if raceCtx.Err() != nil {
			return
		}
		idx := (startIdx + launched) % count
		launched++
		running++
		go func() {
			value, err := call(raceCtx, endpoints[idx])
			results <- outcome{idx: idx, value: value, err: err}
		}()
		if launched < count {
			timer.Reset(stagger)
		} else {
			timer.Stop()
		}
	}
	launch()
	for {
		select {
		case out := <-results:
			running--
			if out.err == nil {
				return out.value, out.idx, nil
			}
			if running == 0 {
				if launched == count {
					return zero, 0, out.err
				}
				launch()
			}
		case <-timer.C:
			if launched < count {
				launch()
			}
		case <-ctx.Done():
			return zero, 0, ctx.Err()
		}
	}
}

type dohAnswer struct {
	Type int    `json:"type"`
	TTL  int    `json:"TTL"`
	Data string `json:"data"`
}

type dohPayload struct {
	Status int         `json:"Status"`
	Answer []dohAnswer `json:"Answer"`
}

func (resolver *dnsResolver) fetchDoH(ctx context.Context, endpoint, host, queryType, subnet string) (dohPayload, error) {
	lookupURL, err := url.Parse(endpoint)
	if err != nil {
		return dohPayload{}, err
	}
	query := lookupURL.Query()
	query.Set("name", host)
	query.Set("type", queryType)
	if subnet != "" {
		query.Set("edns_client_subnet", subnet)
	}
	lookupURL.RawQuery = query.Encode()
	request, err := http.NewRequestWithContext(ctx, http.MethodGet, lookupURL.String(), nil)
	if err != nil {
		return dohPayload{}, err
	}
	request.Header.Set("Accept", "application/dns-json")
	response, err := resolver.client.Do(request)
	if err != nil {
		return dohPayload{}, PublicError(err)
	}
	var payload dohPayload
	err = json.NewDecoder(io.LimitReader(response.Body, 65536)).Decode(&payload)
	response.Body.Close()
	if response.StatusCode != http.StatusOK || err != nil || payload.Status != 0 {
		return dohPayload{}, errors.New("DoH 服务没有返回有效 DNS 记录")
	}
	return payload, nil
}

func (resolver *dnsResolver) queryEndpoint(ctx context.Context, endpoint, host, subnet, kind string) (dnsCacheEntry, error) {
	payload, err := resolver.fetchDoH(ctx, endpoint, host, kind, subnet)
	if err != nil {
		return dnsCacheEntry{}, err
	}
	ttl := 300
	recordType := 1
	if kind == "AAAA" {
		recordType = 28
	}
	var addresses []string
	for _, answer := range payload.Answer {
		if answer.Type != recordType {
			continue
		}
		addresses = append(addresses, answer.Data)
		ttl = min(ttl, answer.TTL)
	}
	addresses, err = parseCDNAddresses(addresses, kind == "AAAA")
	if err != nil {
		return dnsCacheEntry{}, fmt.Errorf("DoH 未返回可用公网地址：%w", err)
	}
	return dnsCacheEntry{addresses: addresses, expires: time.Now().Add(time.Duration(max(1, ttl)) * time.Second)}, nil
}

func (resolver *dnsResolver) queryECHEndpoint(ctx context.Context, endpoint, host string) (echCacheEntry, error) {
	payload, err := resolver.fetchDoH(ctx, endpoint, host, strconv.Itoa(dnsTypeHTTPS), "")
	if err != nil {
		return echCacheEntry{}, err
	}
	now := time.Now()
	for _, answer := range payload.Answer {
		if answer.Type != dnsTypeHTTPS {
			continue
		}
		config, ok := parseECHConfigListAnswer(answer.Data)
		if !ok {
			continue
		}
		ttl := time.Duration(answer.TTL) * time.Second
		if ttl < echMinCacheTTL {
			ttl = echMinCacheTTL
		}
		if ttl > echMaxCacheTTL {
			ttl = echMaxCacheTTL
		}
		return echCacheEntry{config: config, expires: now.Add(ttl)}, nil
	}
	return echCacheEntry{expires: now.Add(echNegativeCacheTTL)}, nil
}

func parseECHConfigListAnswer(data string) ([]byte, bool) {
	value := ""
	for _, name := range []string{"ech", "echconfig"} {
		if found, ok := svcbParamValue(data, name); ok && found != "" {
			value = found
			break
		}
	}
	if value == "" {
		return nil, false
	}
	decoded, err := base64.StdEncoding.DecodeString(value)
	if err != nil {
		decoded, err = base64.RawStdEncoding.DecodeString(value)
	}
	if err != nil || !validECHConfigList(decoded) {
		return nil, false
	}
	return decoded, true
}

func validECHConfigList(config []byte) bool {
	return len(config) >= 6 && int(binary.BigEndian.Uint16(config[:2])) == len(config)-2
}

func svcbParamValue(data, name string) (string, bool) {
	for _, field := range splitSVCBFields(data) {
		key, value, ok := strings.Cut(field, "=")
		if !ok || !strings.EqualFold(key, name) {
			continue
		}
		return value, true
	}
	return "", false
}

func splitSVCBFields(data string) []string {
	var fields []string
	var current strings.Builder
	inQuotes := false
	escaped := false
	for i := 0; i < len(data); i++ {
		character := data[i]
		if escaped {
			current.WriteByte(character)
			escaped = false
			continue
		}
		switch {
		case character == '\\' && inQuotes:
			escaped = true
		case character == '"':
			inQuotes = !inQuotes
		case (character == ' ' || character == '\t' || character == '\r' || character == '\n') && !inQuotes:
			if current.Len() > 0 {
				fields = append(fields, current.String())
				current.Reset()
			}
		default:
			current.WriteByte(character)
		}
	}
	if current.Len() > 0 {
		fields = append(fields, current.String())
	}
	return fields
}
