package core

import (
	"bytes"
	"context"
	"crypto/ecdh"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/base64"
	"encoding/binary"
	"errors"
	"fmt"
	"io"
	"math/big"
	"net"
	"net/http"
	"net/http/httptest"
	"sync"
	"sync/atomic"
	"syscall"
	"testing"
	"time"

	fhttp "github.com/bogdanfinn/fhttp"
)

const testECHRecord = `1 . alpn="h2" ipv4hint="104.21.75.61,172.67.215.30" ech="AEX+DQBBRAAgACADLyZjUWuHVdEFLvDqZJYyEy5eWHeYwMVQ4LjdTczBeAAEAAEAAQASY2xvdWRmbGFyZS1lY2guY29tAAA=" ipv6hint="2606:4700:3032::ac43:d71e,2606:4700:3034::6815:4b3d"`

func testECHConfig(t *testing.T, publicName string, key *ecdh.PrivateKey, id byte) ([]byte, []byte) {
	t.Helper()
	body := &bytes.Buffer{}
	body.WriteByte(id)
	_ = binary.Write(body, binary.BigEndian, uint16(0x0020))
	_ = binary.Write(body, binary.BigEndian, uint16(len(key.PublicKey().Bytes())))
	body.Write(key.PublicKey().Bytes())
	_ = binary.Write(body, binary.BigEndian, uint16(4))
	_ = binary.Write(body, binary.BigEndian, uint16(0x0001))
	_ = binary.Write(body, binary.BigEndian, uint16(0x0001))
	body.WriteByte(32)
	body.WriteByte(byte(len(publicName)))
	body.WriteString(publicName)
	_ = binary.Write(body, binary.BigEndian, uint16(0))

	config := &bytes.Buffer{}
	_ = binary.Write(config, binary.BigEndian, uint16(0xfe0d))
	_ = binary.Write(config, binary.BigEndian, uint16(body.Len()))
	config.Write(body.Bytes())

	list := &bytes.Buffer{}
	_ = binary.Write(list, binary.BigEndian, uint16(config.Len()))
	list.Write(config.Bytes())
	return config.Bytes(), list.Bytes()
}

func testECHCertificate(t *testing.T, host string) (tls.Certificate, *x509.Certificate) {
	t.Helper()
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	template := &x509.Certificate{
		SerialNumber:          big.NewInt(1),
		Subject:               pkix.Name{CommonName: host},
		NotBefore:             time.Now().Add(-time.Hour),
		NotAfter:              time.Now().Add(time.Hour),
		KeyUsage:              x509.KeyUsageDigitalSignature,
		ExtKeyUsage:           []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
		BasicConstraintsValid: true,
		DNSNames:              []string{host},
	}
	der, err := x509.CreateCertificate(rand.Reader, template, template, &key.PublicKey, key)
	if err != nil {
		t.Fatal(err)
	}
	cert, err := x509.ParseCertificate(der)
	if err != nil {
		t.Fatal(err)
	}
	return tls.Certificate{Certificate: [][]byte{der}, PrivateKey: key}, cert
}

func newLocalECHServer(t *testing.T, host string, serverConfig []byte, serverKey *ecdh.PrivateKey, publicName string) (*httptest.Server, *x509.CertPool, *atomic.Bool) {
	t.Helper()
	secretCert, secretX509 := testECHCertificate(t, host)
	publicCert, publicX509 := testECHCertificate(t, publicName)
	accepted := &atomic.Bool{}
	handler := http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		if request.TLS != nil && request.TLS.ECHAccepted {
			accepted.Store(true)
		}
		_, _ = io.WriteString(writer, "ech-ok")
	})
	server := httptest.NewUnstartedServer(handler)
	server.TLS = &tls.Config{
		Certificates: []tls.Certificate{publicCert, secretCert},
		EncryptedClientHelloKeys: []tls.EncryptedClientHelloKey{{
			Config: serverConfig, PrivateKey: serverKey.Bytes(), SendAsRetry: true,
		}},
	}
	server.StartTLS()
	t.Cleanup(server.Close)
	pool := x509.NewCertPool()
	pool.AddCert(publicX509)
	pool.AddCert(secretX509)
	return server, pool, accepted
}

func TestECHConfigAnswerParsing(t *testing.T) {
	config, ok := parseECHConfigListAnswer(testECHRecord)
	if !ok || !validECHConfigList(config) {
		t.Fatalf("parseECHConfigListAnswer = %x, %v", config, ok)
	}
	want, err := base64.StdEncoding.DecodeString("AEX+DQBBRAAgACADLyZjUWuHVdEFLvDqZJYyEy5eWHeYwMVQ4LjdTczBeAAEAAEAAQASY2xvdWRmbGFyZS1lY2guY29tAAA=")
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(config, want) {
		t.Fatalf("config = %x, want %x", config, want)
	}
	if _, ok := parseECHConfigListAnswer(`1 . alpn="h2"`); ok {
		t.Fatal("record without ech unexpectedly parsed")
	}
	if _, ok := parseECHConfigListAnswer(`1 . ech="not-base64"`); ok {
		t.Fatal("invalid ech unexpectedly parsed")
	}
}

func TestDNSResolverCacheECHFromHTTPSRecord(t *testing.T) {
	var calls atomic.Int32
	doh := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		calls.Add(1)
		if request.URL.Query().Get("name") != "t.5gcdn.xyz" || request.URL.Query().Get("type") != "65" {
			t.Errorf("DoH query = %s", request.URL.RawQuery)
		}
		writer.Header().Set("Content-Type", "application/dns-json")
		_, _ = io.WriteString(writer, `{"Status":0,"Answer":[{"type":65,"TTL":300,"data":`+fmt.Sprintf("%q", testECHRecord)+`}]}`)
	}))
	defer doh.Close()
	resolver := newDNSResolver(&http.Transport{})
	resolver.endpoints = []string{doh.URL}
	config, err := resolver.lookupECH(context.Background(), "t.5gcdn.xyz")
	if err != nil || !validECHConfigList(config) {
		t.Fatalf("lookupECH = %x, %v", config, err)
	}
	if _, err := resolver.lookupECH(context.Background(), "t.5gcdn.xyz"); err != nil {
		t.Fatal(err)
	}
	if calls.Load() != 1 {
		t.Fatalf("DoH calls = %d, want 1 cached lookup", calls.Load())
	}
	if got := len(resolver.snapshot()); got != 0 {
		t.Fatalf("HTTPS lookup polluted address cache: %d", got)
	}
}

func TestDNSResolverCacheNegativeECH(t *testing.T) {
	var calls atomic.Int32
	doh := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		calls.Add(1)
		_, _ = io.WriteString(writer, `{"Status":0,"Answer":[{"type":65,"TTL":60,"data":"1 . alpn=\"h2\""}]}`)
	}))
	defer doh.Close()
	resolver := newDNSResolver(&http.Transport{})
	resolver.endpoints = []string{doh.URL}
	config, err := resolver.lookupECH(context.Background(), "no-ech.example")
	if err != nil || len(config) != 0 {
		t.Fatalf("lookupECH = %x, %v", config, err)
	}
	resolver.mu.Lock()
	entry, found := resolver.echCache[dnsGroup(context.Background(), "no-ech.example")+"|no-ech.example"]
	resolver.mu.Unlock()
	if !found || len(entry.config) != 0 || !time.Now().Before(entry.expires) {
		t.Fatalf("negative ECH cache = %+v, found=%v", entry, found)
	}
	config, err = resolver.lookupECH(context.Background(), "no-ech.example")
	if err != nil || len(config) != 0 {
		t.Fatalf("second lookupECH = %x, %v", config, err)
	}
	if calls.Load() != 1 {
		t.Fatalf("DoH calls = %d, want 1 after negative cache", calls.Load())
	}
}

func TestDNSResolverECHLookupDeduplicatesConcurrent(t *testing.T) {
	var calls atomic.Int32
	doh := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		calls.Add(1)
		time.Sleep(100 * time.Millisecond)
		writer.Header().Set("Content-Type", "application/dns-json")
		_, _ = io.WriteString(writer, `{"Status":0,"Answer":[{"type":65,"TTL":300,"data":`+fmt.Sprintf("%q", testECHRecord)+`}]}`)
	}))
	defer doh.Close()
	resolver := newDNSResolver(&http.Transport{})
	resolver.endpoints = []string{doh.URL}
	const workers = 8
	start := make(chan struct{})
	var wait sync.WaitGroup
	results := make([]error, workers)
	for index := 0; index < workers; index++ {
		wait.Add(1)
		go func(index int) {
			defer wait.Done()
			<-start
			config, err := resolver.lookupECH(context.Background(), "t.5gcdn.xyz")
			if err == nil && !validECHConfigList(config) {
				err = errors.New("invalid ECH config")
			}
			results[index] = err
		}(index)
	}
	close(start)
	wait.Wait()
	for _, err := range results {
		if err != nil {
			t.Fatal(err)
		}
	}
	if calls.Load() != 1 {
		t.Fatalf("DoH calls = %d, want 1 shared flight", calls.Load())
	}
}

func TestECHConfigRotationAfterExpiry(t *testing.T) {
	keyA, err := ecdh.X25519().GenerateKey(rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	keyB, err := ecdh.X25519().GenerateKey(rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	_, listA := testECHConfig(t, "public.ech.test.example", keyA, 21)
	_, listB := testECHConfig(t, "public.ech.test.example", keyB, 22)
	var calls atomic.Int32
	doh := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		answer := listA
		if calls.Add(1) > 1 {
			answer = listB
		}
		writer.Header().Set("Content-Type", "application/dns-json")
		_, _ = io.WriteString(writer, `{"Status":0,"Answer":[{"type":65,"TTL":300,"data":"1 . alpn=\"h2\" ech=\"`+base64.StdEncoding.EncodeToString(answer)+`\""}]}`)
	}))
	defer doh.Close()
	resolver := newDNSResolver(&http.Transport{})
	resolver.endpoints = []string{doh.URL}
	first, err := resolver.lookupECH(context.Background(), "ech.test.example")
	if err != nil || !bytes.Equal(first, listA) {
		t.Fatalf("first lookupECH = %x, %v", first, err)
	}
	cacheKey := dnsGroup(context.Background(), "ech.test.example") + "|ech.test.example"
	resolver.mu.Lock()
	entry := resolver.echCache[cacheKey]
	entry.expires = time.Now().Add(-time.Second)
	resolver.echCache[cacheKey] = entry
	resolver.mu.Unlock()
	second, err := resolver.lookupECH(context.Background(), "ech.test.example")
	if err != nil || !bytes.Equal(second, listB) {
		t.Fatalf("rotated lookupECH = %x, %v", second, err)
	}
	if calls.Load() != 2 {
		t.Fatalf("DoH calls = %d, want 2 after expiry", calls.Load())
	}
}

func TestECHNetworkChangeDiscardsLateResult(t *testing.T) {
	const host = "late.example.test"
	key, err := ecdh.X25519().GenerateKey(rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	_, list := testECHConfig(t, "public.example.test", key, 31)
	base := newCoreTransport(nil, false)
	resolver := newDNSResolver(base)
	cdn := newCDNTransport(base, resolver)
	browser := newHuangguoBrowserTransport(cdn, &Downloader{proxyRouter: &proxyRouter{mode: "direct"}})
	for _, success := range []bool{false, true} {
		resolver.storeECH(t.Context(), host, list, time.Minute)
		browser.ech.doRoundTrip = func(*http.Request, string, []byte) (*http.Response, error) {
			browser.CloseIdleConnections()
			if !success {
				return nil, &tls.ECHRejectionError{}
			}
			return &http.Response{Body: http.NoBody, StatusCode: 200, Header: http.Header{}}, nil
		}
		req, _ := http.NewRequestWithContext(t.Context(), "GET", "https://"+host, nil)
		res, ok := browser.tryECH(req, nil, "", true)
		if res != nil {
			res.Body.Close()
		}
		if ok != success || browser.ech.isPreferred(host) || browser.ech.isRejected(host) || !browser.ech.allowFallback(host) || len(resolver.echCache) != 0 {
			t.Fatalf("late ECH result persisted after network change: success=%t", success)
		}
	}
}

func TestECHTransportEmptyRetryMarksRejected(t *testing.T) {
	const host = "ech.test.example"
	key, err := ecdh.X25519().GenerateKey(rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	_, list := testECHConfig(t, "public.ech.test.example", key, 31)
	resolver := newDNSResolver(&http.Transport{})
	resolver.storeECH(context.Background(), host, list, time.Minute)
	ech := newECHTransport(resolver, false)
	var calls atomic.Int32
	ech.doRoundTrip = func(*http.Request, string, []byte) (*http.Response, error) {
		calls.Add(1)
		return nil, &tls.ECHRejectionError{RetryConfigList: nil}
	}
	request, _ := http.NewRequest(http.MethodGet, "https://"+host+"/", nil)
	_, err = ech.RoundTrip(request)
	var rejection *tls.ECHRejectionError
	if !errors.As(err, &rejection) {
		t.Fatalf("err = %v, want ECHRejectionError", err)
	}
	if !ech.isRejected(host) {
		t.Fatal("host should be marked rejected")
	}
	calls.Store(0)
	if _, err := ech.RoundTrip(request); !errors.Is(err, errECHUnavailable) {
		t.Fatalf("second RoundTrip = %v, want errECHUnavailable", err)
	}
	if calls.Load() != 0 {
		t.Fatalf("doRoundTrip calls after rejection = %d, want 0", calls.Load())
	}
}

func TestECHTransportRejectionRetriesOnlyOnce(t *testing.T) {
	const host = "ech.test.example"
	keyA, err := ecdh.X25519().GenerateKey(rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	keyB, err := ecdh.X25519().GenerateKey(rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	_, listA := testECHConfig(t, "public.ech.test.example", keyA, 41)
	_, listB := testECHConfig(t, "public.ech.test.example", keyB, 42)
	resolver := newDNSResolver(&http.Transport{})
	resolver.storeECH(context.Background(), host, listA, time.Minute)
	ech := newECHTransport(resolver, false)
	var calls atomic.Int32
	var lastConfig []byte
	ech.doRoundTrip = func(_ *http.Request, _ string, config []byte) (*http.Response, error) {
		calls.Add(1)
		lastConfig = append([]byte(nil), config...)
		return nil, &tls.ECHRejectionError{RetryConfigList: listB}
	}
	request, _ := http.NewRequest(http.MethodGet, "https://"+host+"/", nil)
	_, err = ech.RoundTrip(request)
	var rejection *tls.ECHRejectionError
	if !errors.As(err, &rejection) {
		t.Fatalf("err = %v, want ECHRejectionError", err)
	}
	if calls.Load() != 2 {
		t.Fatalf("doRoundTrip calls = %d, want exactly 2", calls.Load())
	}
	if !bytes.Equal(lastConfig, listB) {
		t.Fatalf("last config = %x, want retry config %x", lastConfig, listB)
	}
}

func TestECHTransportRoundTripAcceptsECH(t *testing.T) {
	const host = "ech.test.example"
	const publicName = "public.ech.test.example"
	serverKey, err := ecdh.X25519().GenerateKey(rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	serverConfig, list := testECHConfig(t, publicName, serverKey, 7)
	server, pool, accepted := newLocalECHServer(t, host, serverConfig, serverKey, publicName)

	resolver := newDNSResolver(&http.Transport{})
	resolver.storeECH(context.Background(), host, list, time.Minute)
	ech := newECHTransport(resolver, false)
	ech.rootCAs = pool
	ech.dialContext = func(ctx context.Context, network, _ string) (net.Conn, error) {
		return (&net.Dialer{}).DialContext(ctx, network, server.Listener.Addr().String())
	}
	defer ech.CloseIdleConnections()

	request, err := http.NewRequest(http.MethodGet, "https://"+host+"/hello", nil)
	if err != nil {
		t.Fatal(err)
	}
	response, err := ech.RoundTrip(request)
	if err != nil {
		t.Fatalf("ECH RoundTrip failed: %v", err)
	}
	defer response.Body.Close()
	body, err := io.ReadAll(response.Body)
	if err != nil || response.StatusCode != http.StatusOK || string(body) != "ech-ok" {
		t.Fatalf("status=%d body=%q error=%v", response.StatusCode, body, err)
	}
	if !accepted.Load() {
		t.Fatal("server did not accept ECH")
	}
	if response.TLS == nil || !response.TLS.ECHAccepted {
		t.Fatalf("client ConnectionState = %+v, want ECHAccepted", response.TLS)
	}
}

func TestECHTransportRetriesWithServerRetryConfig(t *testing.T) {
	const host = "ech.test.example"
	const publicName = "public.ech.test.example"
	serverKey, err := ecdh.X25519().GenerateKey(rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	staleKey, err := ecdh.X25519().GenerateKey(rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	serverConfig, _ := testECHConfig(t, publicName, serverKey, 9)
	_, staleList := testECHConfig(t, publicName, staleKey, 9)
	server, pool, accepted := newLocalECHServer(t, host, serverConfig, serverKey, publicName)

	resolver := newDNSResolver(&http.Transport{})
	resolver.storeECH(context.Background(), host, staleList, time.Minute)
	ech := newECHTransport(resolver, false)
	ech.rootCAs = pool
	ech.dialContext = func(ctx context.Context, network, _ string) (net.Conn, error) {
		return (&net.Dialer{}).DialContext(ctx, network, server.Listener.Addr().String())
	}
	defer ech.CloseIdleConnections()

	request, err := http.NewRequest(http.MethodGet, "https://"+host+"/retry", nil)
	if err != nil {
		t.Fatal(err)
	}
	response, err := ech.RoundTrip(request)
	if err != nil {
		t.Fatalf("ECH retry failed: %v", err)
	}
	defer response.Body.Close()
	body, _ := io.ReadAll(response.Body)
	if response.StatusCode != http.StatusOK || string(body) != "ech-ok" || !accepted.Load() {
		t.Fatalf("status=%d body=%q accepted=%v", response.StatusCode, body, accepted.Load())
	}
	if response.TLS == nil || !response.TLS.ECHAccepted {
		t.Fatalf("retry did not negotiate ECH: %+v", response.TLS)
	}
}

type failingBrowserClient struct {
	do func(*fhttp.Request) (*fhttp.Response, error)
}

func (client *failingBrowserClient) Do(request *fhttp.Request) (*fhttp.Response, error) {
	return client.do(request)
}

func (*failingBrowserClient) CloseIdleConnections() {}

func TestBrowserTransportRetriesResetWithECHAndRemembersHost(t *testing.T) {
	const source = "echbrowserfixture"
	const host = "ech.test.example"
	data := t.TempDir()
	writeBrowserModuleFixture(t, data, source, fmt.Sprintf(`{"id":%q,"name":"ECH fixture","version":"1.0.0","runtime":"js","api":1,"adult":false,"hosts":[%q],"baseUrl":"https://%s","browserFingerprint":true}`, source, host, host), `module.exports = {};`)
	engine, err := newNativeEngine(data, t.TempDir(), "")
	if err != nil {
		t.Fatal(err)
	}
	browser := engine.downloader.client.Transport.(*http3FallbackTransport).tcp.(*huangguoBrowserTransport)
	browser.router.mu.Lock()
	browser.router.mode = "direct"
	browser.router.mu.Unlock()
	cdn := browser.base.(*cdnTransport)

	serverKey, _ := ecdh.X25519().GenerateKey(rand.Reader)
	serverConfig, list := testECHConfig(t, "public.ech.test.example", serverKey, 3)
	server, pool, accepted := newLocalECHServer(t, host, serverConfig, serverKey, "public.ech.test.example")
	cdn.resolver.storeECH(context.Background(), host, list, time.Minute)
	browser.ech.rootCAs = pool
	browser.ech.dialContext = func(ctx context.Context, network, _ string) (net.Conn, error) {
		return (&net.Dialer{}).DialContext(ctx, network, server.Listener.Addr().String())
	}
	defer browser.ech.CloseIdleConnections()

	var clientCalls atomic.Int32
	browser.newClient = func(string, bool) (browserHTTPClient, error) {
		return &failingBrowserClient{do: func(*fhttp.Request) (*fhttp.Response, error) {
			clientCalls.Add(1)
			return nil, &net.OpError{Op: "read", Net: "tcp", Err: syscall.ECONNRESET}
		}}, nil
	}
	ctx, cancel := context.WithTimeout(withProxySource(context.Background(), source), 5*time.Second)
	defer cancel()
	for attempt := 0; attempt < 2; attempt++ {
		request, err := http.NewRequestWithContext(ctx, http.MethodGet, "https://"+host+"/cover.jpg", nil)
		if err != nil {
			t.Fatal(err)
		}
		request.Header.Set("Referer", "https://"+host+"/watch")
		response, err := browser.RoundTrip(request)
		if err != nil {
			t.Fatalf("attempt %d: %v", attempt, err)
		}
		body, readErr := io.ReadAll(response.Body)
		response.Body.Close()
		if readErr != nil || response.StatusCode != http.StatusOK || string(body) != "ech-ok" {
			t.Fatalf("attempt %d status=%d body=%q error=%v", attempt, response.StatusCode, body, readErr)
		}
	}
	if clientCalls.Load() != 1 {
		t.Fatalf("tls-client calls = %d, want 1 (second request should use preferred ECH)", clientCalls.Load())
	}
	if !accepted.Load() {
		t.Fatal("server did not accept ECH")
	}
}

func TestShouldRetryWithECHErrors(t *testing.T) {
	if !shouldRetryWithECH(&net.OpError{Op: "read", Net: "tcp", Err: syscall.ECONNRESET}) {
		t.Fatal("ECONNRESET should trigger ECH retry")
	}
	if !shouldRetryWithECH(io.ErrUnexpectedEOF) {
		t.Fatal("unexpected EOF should trigger ECH retry")
	}
	if !shouldRetryWithECH(errors.New("HTTP/3 request failed: timeout")) {
		t.Fatal("HTTP/3 racing failure should trigger ECH retry")
	}
	if shouldRetryWithECH(context.Canceled) {
		t.Fatal("context cancellation must not trigger ECH retry")
	}
	if shouldRetryWithECH(net.ErrClosed) {
		t.Fatal("closed idle connection must not trigger ECH retry")
	}
	if shouldRetryWithECH(errors.New("server closed idle connection")) {
		t.Fatal("server-closed idle connection must not trigger ECH retry")
	}
	if shouldRetryWithECH(errors.New("dns: no such host")) {
		t.Fatal("unclassified non-transport error should not trigger ECH retry")
	}
}
