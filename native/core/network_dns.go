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
		if strings.Count(key, "|") != 2 || validateCDNAddresses(entry.Addresses) != nil || !now.Before(entry.Expires) {
			continue
		}
		resolver.cache[key] = dnsCacheEntry{addresses: entry.Addresses, expires: entry.Expires}
	}
}

type dnsResolver struct {
	client       *http.Client
	mu           sync.Mutex
	cache        map[string]dnsCacheEntry
	inFlight     map[string]chan struct{}
	echCache     map[string]echCacheEntry
	echInFlight  map[string]chan struct{}
	endpoints    []string
	generation   uint64
	preferredIdx atomic.Int32
}

func newDNSResolver(transport *http.Transport) *dnsResolver {
	lookupTransport := transport.Clone()
	lookupTransport.TLSClientConfig = nil
	lookupTransport.ResponseHeaderTimeout = 4 * time.Second
	return &dnsResolver{
		client: &http.Client{Transport: lookupTransport, Timeout: 4 * time.Second},
		cache:  map[string]dnsCacheEntry{}, inFlight: map[string]chan struct{}{},
		echCache: map[string]echCacheEntry{}, echInFlight: map[string]chan struct{}{},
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
	if resolver.client != nil {
		resolver.client.CloseIdleConnections()
	}
	resolver.mu.Lock()
	resolver.generation++
	resolver.cache = map[string]dnsCacheEntry{}
	resolver.echCache = map[string]echCacheEntry{}
	resolver.inFlight = map[string]chan struct{}{}
	resolver.echInFlight = map[string]chan struct{}{}
	resolver.mu.Unlock()
}

func (resolver *dnsResolver) lookupEntry(ctx context.Context, host, subnet string) (dnsCacheEntry, error) {
	host = strings.TrimSuffix(strings.ToLower(host), ".")
	group := dnsGroup(ctx, host)
	cacheKey := group + "|" + host + "|" + subnet
	var generation uint64
	var flightKey string
	var pending chan struct{}
	for {
		resolver.mu.Lock()
		if entry, found := resolver.cache[cacheKey]; found && time.Now().Before(entry.expires) {
			resolver.mu.Unlock()
			return entry, nil
		}
		generation = resolver.generation
		flightKey = fmt.Sprintf("%d|%s", generation, cacheKey)
		if current := resolver.inFlight[flightKey]; current != nil {
			resolver.mu.Unlock()
			select {
			case <-current:
				continue
			case <-ctx.Done():
				return dnsCacheEntry{}, ctx.Err()
			}
		}
		pending = make(chan struct{})
		resolver.inFlight[flightKey] = pending
		resolver.mu.Unlock()
		break
	}
	entry, err := resolver.query(ctx, host, subnet, group)
	resolver.mu.Lock()
	if err == nil && generation == resolver.generation {
		resolver.cache[cacheKey] = entry
	}
	close(pending)
	delete(resolver.inFlight, flightKey)
	resolver.mu.Unlock()
	return entry, err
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

func (resolver *dnsResolver) query(ctx context.Context, host, subnet, group string) (dnsCacheEntry, error) {
	endpoints := resolver.dohEndpoints(group)
	return raceDoH(resolver, ctx, endpoints, errors.New("DoH 未返回公网 IPv4 地址"), func(ctx context.Context, endpoint string) (dnsCacheEntry, error) {
		return resolver.queryEndpoint(ctx, endpoint, host, subnet)
	})
}

func (resolver *dnsResolver) dohEndpoints(group string) []string {
	if len(resolver.endpoints) > 0 {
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
	var generation uint64
	var flightKey string
	var pending chan struct{}
	for {
		resolver.mu.Lock()
		if entry, found := resolver.echCache[cacheKey]; found && time.Now().Before(entry.expires) {
			config := append([]byte(nil), entry.config...)
			resolver.mu.Unlock()
			return config, nil
		}
		generation = resolver.generation
		flightKey = fmt.Sprintf("%d|%s", generation, cacheKey)
		if current := resolver.echInFlight[flightKey]; current != nil {
			resolver.mu.Unlock()
			select {
			case <-current:
				continue
			case <-ctx.Done():
				return nil, ctx.Err()
			}
		}
		if resolver.echInFlight == nil {
			resolver.echInFlight = map[string]chan struct{}{}
		}
		pending = make(chan struct{})
		resolver.echInFlight[flightKey] = pending
		resolver.mu.Unlock()
		break
	}
	leaderCtx, cancelLeader := context.WithTimeout(context.Background(), echDOHTimeout)
	entry, err := resolver.queryECH(leaderCtx, host, group)
	cancelLeader()
	resolver.mu.Lock()
	if err == nil && generation == resolver.generation {
		if resolver.echCache == nil {
			resolver.echCache = map[string]echCacheEntry{}
		}
		resolver.echCache[cacheKey] = entry
	}
	close(pending)
	delete(resolver.echInFlight, flightKey)
	resolver.mu.Unlock()
	if err != nil {
		return nil, err
	}
	return append([]byte(nil), entry.config...), nil
}

func (resolver *dnsResolver) storeECH(ctx context.Context, host string, config []byte, ttl time.Duration) {
	host = strings.TrimSuffix(strings.ToLower(host), ".")
	if !isPublicDNSName(host) || !validECHConfigList(config) {
		return
	}
	if ttl < echMinCacheTTL {
		ttl = echMinCacheTTL
	}
	if ttl > echMaxCacheTTL {
		ttl = echMaxCacheTTL
	}
	cacheKey := dnsGroup(ctx, host) + "|" + host
	resolver.mu.Lock()
	if resolver.echCache == nil {
		resolver.echCache = map[string]echCacheEntry{}
	}
	resolver.echCache[cacheKey] = echCacheEntry{config: append([]byte(nil), config...), expires: time.Now().Add(ttl)}
	resolver.mu.Unlock()
}

func (resolver *dnsResolver) queryECH(ctx context.Context, host, group string) (echCacheEntry, error) {
	endpoints := resolver.dohEndpoints(group)
	return raceDoH(resolver, ctx, endpoints, errors.New("DoH 未返回有效 HTTPS 记录"), func(ctx context.Context, endpoint string) (echCacheEntry, error) {
		return resolver.queryECHEndpoint(ctx, endpoint, host)
	})
}

func raceDoH[T any](resolver *dnsResolver, ctx context.Context, endpoints []string, emptyErr error, call func(context.Context, string) (T, error)) (T, error) {
	var zero T
	count := len(endpoints)
	if count == 0 {
		return zero, emptyErr
	}
	if count == 1 {
		return call(ctx, endpoints[0])
	}
	startIdx := int(resolver.preferredIdx.Load())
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
	launch := func(idx int) {
		endpoint := endpoints[idx]
		go func() {
			value, err := call(raceCtx, endpoint)
			results <- outcome{idx: idx, value: value, err: err}
		}()
	}
	launched := 0
	completed := 0
	lastErr := emptyErr
	launch(startIdx)
	launched = 1
	timer := time.NewTimer(350 * time.Millisecond)
	defer timer.Stop()
	for completed < count {
		if launched < count {
			select {
			case out := <-results:
				completed++
				if out.err == nil {
					resolver.preferredIdx.Store(int32(out.idx))
					return out.value, nil
				}
				lastErr = out.err
				if completed == launched {
					launch((startIdx + launched) % count)
					launched++
					if !timer.Stop() {
						select {
						case <-timer.C:
						default:
						}
					}
					timer.Reset(350 * time.Millisecond)
				}
			case <-timer.C:
				launch((startIdx + launched) % count)
				launched++
				if launched < count {
					timer.Reset(350 * time.Millisecond)
				}
			case <-ctx.Done():
				return zero, ctx.Err()
			}
		} else {
			select {
			case out := <-results:
				completed++
				if out.err == nil {
					resolver.preferredIdx.Store(int32(out.idx))
					return out.value, nil
				}
				lastErr = out.err
			case <-ctx.Done():
				return zero, ctx.Err()
			}
		}
	}
	return zero, lastErr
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

func (resolver *dnsResolver) queryEndpoint(ctx context.Context, endpoint, host, subnet string) (dnsCacheEntry, error) {
	payload, err := resolver.fetchDoH(ctx, endpoint, host, "A", subnet)
	if err != nil {
		return dnsCacheEntry{}, err
	}
	entry := dnsCacheEntry{}
	ttl := 300
	var addressErr error
	for _, answer := range payload.Answer {
		if answer.Type != 1 {
			continue
		}
		address := net.ParseIP(answer.Data)
		if address == nil || address.To4() == nil {
			addressErr = errors.New("DoH 返回无效 IPv4 地址")
			break
		}
		entry.addresses = append(entry.addresses, address.String())
		if answer.TTL < ttl {
			ttl = answer.TTL
		}
	}
	if addressErr == nil {
		addressErr = validateCDNAddresses(entry.addresses)
	}
	if addressErr != nil {
		return dnsCacheEntry{}, fmt.Errorf("DoH 未返回可用公网 IPv4 地址：%w", addressErr)
	}
	if ttl < 1 {
		ttl = 1
	}
	entry.expires = time.Now().Add(time.Duration(ttl) * time.Second)
	return entry, nil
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
