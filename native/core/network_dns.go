package core

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/url"
	"strings"
	"sync"
	"time"
)

const dnsAlternateSubnet = "8.8.8.0/24"

type dnsCacheEntry struct {
	addresses []string
	expires   time.Time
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
	client     *http.Client
	mu         sync.Mutex
	cache      map[string]dnsCacheEntry
	inFlight   map[string]chan struct{}
	endpoints  []string
	generation uint64
}

func newDNSResolver(transport *http.Transport) *dnsResolver {
	lookupTransport := transport.Clone()
	lookupTransport.TLSClientConfig = nil
	lookupTransport.ResponseHeaderTimeout = 4 * time.Second
	return &dnsResolver{
		client: &http.Client{Transport: lookupTransport, Timeout: 4 * time.Second},
		cache:  map[string]dnsCacheEntry{}, inFlight: map[string]chan struct{}{},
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
	resolver.cache = map[string]dnsCacheEntry{}
	resolver.mu.Unlock()
}

func (resolver *dnsResolver) lookupEntry(ctx context.Context, host, subnet string) (dnsCacheEntry, error) {
	host = strings.TrimSuffix(strings.ToLower(host), ".")
	group := dnsGroup(ctx, host)
	cacheKey := group + "|" + host + "|" + subnet
	var generation uint64
	var flightKey string
	for {
		resolver.mu.Lock()
		if entry, found := resolver.cache[cacheKey]; found && time.Now().Before(entry.expires) {
			resolver.mu.Unlock()
			return entry, nil
		}
		generation = resolver.generation
		flightKey = fmt.Sprintf("%d|%s", generation, cacheKey)
		if pending := resolver.inFlight[flightKey]; pending != nil {
			resolver.mu.Unlock()
			select {
			case <-pending:
				continue
			case <-ctx.Done():
				return dnsCacheEntry{}, ctx.Err()
			}
		}
		resolver.inFlight[flightKey] = make(chan struct{})
		resolver.mu.Unlock()
		break
	}
	entry, err := resolver.query(ctx, host, subnet, group)
	resolver.mu.Lock()
	if err == nil && generation == resolver.generation {
		resolver.cache[cacheKey] = entry
	}
	close(resolver.inFlight[flightKey])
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
	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	endpoints := resolver.endpoints
	if len(endpoints) == 0 {
		const ali = "https://dns.alidns.com/resolve"
		const google = "https://dns.google/resolve"
		switch group {
		case "cn":
			endpoints = []string{ali, "https://doh.pub/dns-query"}
		case "global":
			endpoints = []string{google, "https://cloudflare-dns.com/dns-query"}
		default:
			endpoints = []string{ali, google}
		}
	}
	type result struct {
		entry dnsCacheEntry
		err   error
	}
	results := make(chan result, len(endpoints))
	for _, endpoint := range endpoints {
		go func(endpoint string) {
			entry, err := resolver.queryEndpoint(ctx, endpoint, host, subnet)
			results <- result{entry, err}
		}(endpoint)
	}
	var lastErr error
	for range endpoints {
		select {
		case <-ctx.Done():
			return dnsCacheEntry{}, ctx.Err()
		case result := <-results:
			if result.err == nil {
				return result.entry, nil
			}
			lastErr = result.err
		}
	}
	return dnsCacheEntry{}, lastErr
}

func (resolver *dnsResolver) queryEndpoint(ctx context.Context, endpoint, host, subnet string) (dnsCacheEntry, error) {
	lookupURL, err := url.Parse(endpoint)
	if err != nil {
		return dnsCacheEntry{}, err
	}
	query := lookupURL.Query()
	query.Set("name", host)
	query.Set("type", "A")
	if subnet != "" {
		query.Set("edns_client_subnet", subnet)
	}
	lookupURL.RawQuery = query.Encode()
	request, err := http.NewRequestWithContext(ctx, http.MethodGet, lookupURL.String(), nil)
	if err != nil {
		return dnsCacheEntry{}, err
	}
	request.Header.Set("Accept", "application/dns-json")
	response, err := resolver.client.Do(request)
	if err != nil {
		return dnsCacheEntry{}, PublicError(err)
	}
	var payload struct {
		Status int `json:"Status"`
		Answer []struct {
			Type int    `json:"type"`
			TTL  int    `json:"TTL"`
			Data string `json:"data"`
		} `json:"Answer"`
	}
	err = json.NewDecoder(io.LimitReader(response.Body, 65536)).Decode(&payload)
	response.Body.Close()
	if response.StatusCode != http.StatusOK || err != nil || payload.Status != 0 {
		return dnsCacheEntry{}, errors.New("DoH 服务没有返回有效 DNS 记录")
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
