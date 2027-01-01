package core

import (
	"bytes"
	"context"
	"crypto/aes"
	"crypto/cipher"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"image"
	"image/png"
	"net/http"
	"net/http/httptest"
	"os"
	"strings"
	"sync/atomic"
	"testing"
)

func TestOptInImageTransformCacheAndRedirects(t *testing.T) {
	const source = "imagetransformfixture"
	key := []byte("0123456789abcdef")
	iv := []byte("abcdef0123456789")
	block, err := aes.NewCipher(key)
	if err != nil {
		t.Fatal(err)
	}
	encrypt := func(data []byte) []byte {
		pad := aes.BlockSize - len(data)%aes.BlockSize
		result := append(append([]byte(nil), data...), bytes.Repeat([]byte{byte(pad)}, pad)...)
		cipher.NewCBCEncrypter(block, iv).CryptBlocks(result, result)
		return result
	}
	var pngData bytes.Buffer
	if err := png.Encode(&pngData, image.NewRGBA(image.Rect(0, 0, 2, 2))); err != nil {
		t.Fatal(err)
	}
	good := encrypt(pngData.Bytes())
	chained := encrypt([]byte(base64.StdEncoding.EncodeToString(pngData.Bytes())))
	invalid := encrypt([]byte("\x89PNG\r\n\x1a\ntruncated"))
	var serveChain atomic.Bool
	var redirected atomic.Int32
	var receivedReferer atomic.Value
	cdn := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		redirected.Add(1)
		receivedReferer.Store(r.Referer())
		_, _ = w.Write(good)
	}))
	defer cdn.Close()
	var requests atomic.Int32
	origin := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		requests.Add(1)
		switch r.URL.Path {
		case "/blocked":
			http.Redirect(w, r, strings.Replace(cdn.URL, "127.0.0.1", "localhost", 1), http.StatusFound)
		case "/redirect":
			http.Redirect(w, r, cdn.URL, http.StatusFound)
		case "/invalid":
			_, _ = w.Write(invalid)
		case "/plain":
			_, _ = w.Write(pngData.Bytes())
		default:
			if serveChain.Load() {
				_, _ = w.Write(chained)
				return
			}
			_, _ = w.Write(good)
		}
	}))
	defer origin.Close()
	manifest := fmt.Sprintf(`{"id":%q,"name":"Images","runtime":"js","api":1,"adult":false,"baseUrl":%q,"hosts":["127.0.0.1"],"capabilities":["imageTransform"]}`, source, origin.URL)
	cbc := fmt.Sprintf(`{mode:'aes-cbc', key:%q, iv:%q}`, base64.StdEncoding.EncodeToString(key), base64.RawStdEncoding.EncodeToString(iv))
	const code = `exports.imageTransform = function(kind, url) {
		if (url.endsWith('/plain')) return null;
		if (!['cover', 'live', 'avatar', 'icon'].includes(kind)) throw new Error('bad kind');
		return %s;
	};`
	install := func(script string) {
		module, err := parseModule([]byte(manifest), []byte(script))
		if err != nil {
			t.Fatal(err)
		}
		Unregister(source)
		Register(module.descriptor(), module.provider)
	}
	install(fmt.Sprintf(code, cbc))
	t.Cleanup(func() { Unregister(source) })
	downloader := &Downloader{client: origin.Client()}
	cache := newNativeCoverCache(t.TempDir(), downloader)
	engine := &nativeEngine{downloader: downloader, covers: cache}
	ctx := context.Background()
	live := func(kind, suffix string) (string, error) {
		result, err := engine.loadLiveImage(ctx, source, kind, origin.URL+suffix)
		return result["path"], err
	}
	cover := LibraryDrama{ID: source + ":1", Source: source, Cover: origin.URL + "/cover"}
	path, err := cache.loadAddress(ctx, cover, false)
	if err != nil {
		t.Fatal(err)
	}
	if data, err := os.ReadFile(path); err != nil || !bytes.Equal(data, pngData.Bytes()) {
		t.Fatalf("cached data length = %d, err = %v", len(data), err)
	}
	if cached, err := cache.loadAddress(ctx, cover, false); err != nil || cached != path || requests.Load() != 1 {
		t.Fatalf("cached cover = %q, requests = %d, err = %v", cached, requests.Load(), err)
	}
	if icon, err := live("icon", "/cover"); err != nil || icon == "" || icon == path || requests.Load() != 2 {
		t.Fatalf("cached icon = %q, requests = %d, err = %v", icon, requests.Load(), err)
	}
	if plain, err := live("live", "/plain"); err != nil || plain != "" || requests.Load() != 2 {
		t.Fatalf("plaintext image = %q, requests = %d, err = %v", plain, requests.Load(), err)
	}
	if invalid, err := live("avatar", "/invalid"); !errors.Is(err, errInvalidTransformedImage) || invalid != "" {
		t.Fatalf("invalid image = %q, err = %v", invalid, err)
	}
	if blocked, err := live("live", "/blocked"); err == nil || blocked != "" || redirected.Load() != 0 {
		t.Fatalf("undeclared redirect = %q, CDN requests = %d, err = %v", blocked, redirected.Load(), err)
	}
	if served, err := live("live", "/redirect"); err != nil || served == "" || redirected.Load() != 1 || receivedReferer.Load() != "" {
		t.Fatalf("allowed redirect = %q, CDN requests = %d, referer = %v, err = %v", served, redirected.Load(), receivedReferer.Load(), err)
	}
	serveChain.Store(true)
	install(fmt.Sprintf(code, `{steps:[`+cbc+`,{mode:'base64'}]}`))
	before := requests.Load()
	updated, err := cache.loadAddress(ctx, cover, false)
	if err != nil || updated == "" || updated == path || requests.Load() != before+1 {
		t.Fatalf("chained cover = %q, original = %q, requests = %d, err = %v", updated, path, requests.Load()-before, err)
	}
	if data, err := os.ReadFile(updated); err != nil || !bytes.Equal(data, pngData.Bytes()) {
		t.Fatalf("cached chained data length = %d, err = %v", len(data), err)
	}
	if cached, err := cache.loadAddress(ctx, cover, false); err != nil || cached != updated || requests.Load() != before+1 {
		t.Fatalf("cached chained cover = %q, requests = %d, err = %v", cached, requests.Load()-before, err)
	}
	if icon, err := live("icon", "/cover"); err != nil || icon == "" || icon == updated || requests.Load() != before+2 {
		t.Fatalf("chained icon = %q, requests = %d, err = %v", icon, requests.Load()-before, err)
	}
	tlsOrigin := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		http.Redirect(w, r, cdn.URL, http.StatusFound)
	}))
	defer tlsOrigin.Close()
	downloader.client = tlsOrigin.Client()
	if result, err := engine.loadLiveImage(ctx, source, "live", tlsOrigin.URL); err == nil || len(result) != 0 || redirected.Load() != 1 {
		t.Fatalf("HTTPS downgrade = %v, CDN requests = %d, err = %v", result, redirected.Load(), err)
	}
	manifest = strings.Replace(manifest, `["imageTransform"]`, `[]`, 1)
	install(`exports.imageTransform = function() { throw new Error('undeclared'); };`)
	cover.Cover = origin.URL + "/plain"
	if legacy, err := cache.loadAddress(ctx, cover, false); err != nil || legacy == "" {
		t.Fatalf("legacy cover = %q, err = %v", legacy, err)
	}
}

func TestImageTransformFormatsAndResponseDiagnostics(t *testing.T) {
	const source = "imageformatfixture"
	var buf bytes.Buffer
	if err := png.Encode(&buf, image.NewRGBA(image.Rect(0, 0, 2, 3))); err != nil {
		t.Fatal(err)
	}
	plain := buf.Bytes()
	key := []byte("0123456789abcdefghijklmn")
	iv := []byte("0123456789abcdef")
	nonce := []byte("0123456789ab")
	block, err := aes.NewCipher(key)
	if err != nil {
		t.Fatal(err)
	}
	ctr := make([]byte, len(plain))
	cipher.NewCTR(block, iv).XORKeyStream(ctr, plain)
	gcm, err := cipher.NewGCM(block)
	if err != nil {
		t.Fatal(err)
	}
	sealed := gcm.Seal(nil, nonce, plain, nil)
	tampered := bytes.Clone(sealed)
	tampered[len(tampered)-1] ^= 1
	xor := bytes.Clone(plain)
	xorKey := []byte{0, 0x45, 0xff}
	for i := range 13 {
		xor[i] ^= xorKey[i%len(xorKey)]
	}
	encode := base64.StdEncoding.EncodeToString
	legacyText := []byte("data:image/png;base64," + encode(plain))
	for i := range legacyText {
		legacyText[i] ^= 18
	}
	legacyXOR := bytes.Clone(plain)
	const legacyKey = "2019ysapp7527"
	for i := range min(100, len(legacyXOR)) {
		legacyXOR[i] ^= legacyKey[i%len(legacyKey)]
	}
	ctrTransform := nativeImageTransform{Mode: "aes-ctr", Key: encode(key), IV: encode(iv)}
	gcmTransform := nativeImageTransform{Mode: "aes-gcm", Key: encode(key), Nonce: encode(nonce)}
	base64Transform := nativeImageTransform{Mode: "base64"}
	cbcKey := key[:16]
	cbc, err := aes.NewCipher(cbcKey)
	if err != nil {
		t.Fatal(err)
	}
	encrypt := func(text string) []byte {
		data := Pkcs7Pad([]byte(text), aes.BlockSize)
		cipher.NewCBCEncrypter(cbc, iv).CryptBlocks(data, data)
		return data
	}
	badPadding := make([]byte, aes.BlockSize)
	cipher.NewCBCEncrypter(cbc, iv).CryptBlocks(badPadding, badPadding)
	chain := nativeImageTransform{Steps: json.RawMessage(fmt.Sprintf(
		`[{"mode":"aes-cbc","key":%q,"iv":%q},{"mode":"base64"}]`, encode(cbcKey), encode(iv),
	))}
	invalidChain := nativeImageTransform{Steps: json.RawMessage(`[{"mode":"base64"}]`)}
	challenge := []byte(`<!doctype html><title>Just a moment</title><script>window._cf_chl_opt={}</script>`)
	cases := []struct {
		name        string
		transform   *nativeImageTransform
		status      int
		contentType string
		body        []byte
		wantCode    string
		wantMessage string
	}{
		{name: "ctr", transform: &ctrTransform, body: ctr},
		{name: "gcm", transform: &gcmTransform, body: sealed},
		{name: "base64-padded", transform: &base64Transform, body: []byte(encode(plain)), contentType: "text/plain"},
		{name: "base64-raw", transform: &base64Transform, body: []byte(base64.RawStdEncoding.EncodeToString(plain))},
		{name: "chain-padded", transform: &chain, body: encrypt(encode(plain))},
		{name: "chain-raw", transform: &chain, body: encrypt(base64.RawStdEncoding.EncodeToString(plain))},
		{name: "chain-invalid-spec", transform: &invalidChain, wantCode: "cover_transform_invalid", wantMessage: "转换参数无效"},
		{name: "chain-invalid-ciphertext-length", transform: &chain, body: []byte("1234567890abcdef0"), wantCode: "cover_decode", wantMessage: "解码失败"},
		{name: "chain-invalid-padding", transform: &chain, body: badPadding, wantCode: "cover_decode", wantMessage: "解码失败"},
		{name: "chain-invalid-base64", transform: &chain, body: encrypt(encode(plain) + "\n"), wantCode: "cover_decode", wantMessage: "解码失败"},
		{name: "chain-invalid-image", transform: &chain, body: encrypt(encode(plain[:len(plain)-5])), wantCode: "cover_decode", wantMessage: "解码失败"},
		{name: "chain-response-too-large", transform: &chain, wantMessage: "海报文件过大"},
		{name: "xor", transform: &nativeImageTransform{Mode: "xor", Key: encode(xorKey), Limit: 13}, body: xor},
		{name: "legacy-plaintext", body: plain, contentType: "text/html"},
		{name: "legacy-text", body: legacyText},
		{name: "legacy-xor", body: legacyXOR},
		{name: "invalid-spec", transform: &nativeImageTransform{Mode: "aes-gcm", Key: encode(key), Nonce: encode(iv)}, body: sealed, wantCode: "cover_transform_invalid", wantMessage: "转换参数无效"},
		{name: "bad-tag", transform: &gcmTransform, body: tampered, wantCode: "cover_decode", wantMessage: "解码失败"},
		{name: "truncated-image", transform: &base64Transform, body: []byte(encode(plain[:len(plain)-5])), wantCode: "cover_decode", wantMessage: "解码失败"},
		{name: "garbage", body: []byte("garbage"), wantCode: "cover_decode", wantMessage: "解码失败"},
		{name: "missing", transform: &base64Transform, status: http.StatusNotFound, body: []byte("<html>missing</html>"), wantCode: "cover_http", wantMessage: "HTTP 404"},
		{name: "forbidden", status: http.StatusForbidden, body: []byte("<html>forbidden</html>"), wantCode: sourceForbiddenCode, wantMessage: "HTTP 403"},
		{name: "html-sniffed", transform: &base64Transform, contentType: "application/octet-stream", body: []byte("\xef\xbb\xbf \n<html>login</html>"), wantCode: "cover_html", wantMessage: "HTML 页面"},
		{name: "html-declared", contentType: "text/html; charset=utf-8", body: []byte("<title>login</title>"), wantCode: "cover_html", wantMessage: "HTML 页面"},
		{name: "challenge-ok", transform: &ctrTransform, body: challenge, wantCode: sourceChallengeCode, wantMessage: "HTTP 200"},
		{name: "challenge-forbidden", transform: &chain, status: http.StatusForbidden, body: challenge, wantCode: sourceChallengeCode, wantMessage: "HTTP 403"},
		{name: "challenge-header", transform: &ctrTransform, body: ctr, wantCode: sourceChallengeCode, wantMessage: "人机验证"},
	}
	routes := make(map[string]int, len(cases))
	transforms := make(map[string]*nativeImageTransform, len(cases))
	for i, tc := range cases {
		routes[tc.name] = i
		transforms[tc.name] = tc.transform
	}
	var invalidRequests atomic.Int32
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		tc := cases[routes[strings.TrimPrefix(r.URL.Path, "/")]]
		if tc.wantCode == "cover_transform_invalid" {
			invalidRequests.Add(1)
		}
		if tc.name == "chain-response-too-large" {
			w.Header().Set("Content-Length", fmt.Sprint(nativeCoverMaxBytes+1))
		}
		if tc.name == "challenge-header" {
			w.Header().Set("Cf-Mitigated", "challenge")
		}
		if tc.contentType != "" {
			w.Header().Set("Content-Type", tc.contentType)
		}
		if tc.status != 0 {
			w.WriteHeader(tc.status)
		}
		_, _ = w.Write(tc.body)
	}))
	defer server.Close()
	params, err := json.Marshal(transforms)
	if err != nil {
		t.Fatal(err)
	}
	manifest := fmt.Sprintf(`{"id":%q,"name":"Image Formats","runtime":"js","api":1,"adult":false,"baseUrl":%q,"hosts":["127.0.0.1"],"capabilities":["imageTransform"]}`, source, server.URL)
	code := fmt.Sprintf(`const transforms = %s;
		exports.imageTransform = function(kind, url) { return transforms[url.split('/').pop()]; };`, params)
	module, err := parseModule([]byte(manifest), []byte(code))
	if err != nil {
		t.Fatal(err)
	}
	Register(module.descriptor(), module.provider)
	t.Cleanup(func() { Unregister(source) })

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			directory := t.TempDir()
			log := newDiagnosticLog(directory)
			cache := newNativeCoverCache(directory, &Downloader{client: server.Client(), diagnostics: log})
			drama := LibraryDrama{ID: source + ":1", Source: source, Cover: server.URL + "/" + tc.name}
			path, err := cache.loadAddress(context.Background(), drama, false)
			if tc.wantMessage == "" {
				if err != nil {
					t.Fatal(err)
				}
				data, err := os.ReadFile(path)
				if err != nil || !bytes.Equal(data, plain) {
					t.Fatalf("cache contents len=%d, err=%v", len(data), err)
				}
				return
			}
			if path != "" || err == nil || !strings.Contains(err.Error(), tc.wantMessage) {
				t.Fatalf("path=%q, err=%v, want %q", path, err, tc.wantMessage)
			}
			data, err := os.ReadFile(log.path)
			if err != nil {
				t.Fatal(err)
			}
			var event diagnosticEvent
			if err := json.Unmarshal(data, &event); err != nil || event.Event != "cover_failed" || event.Code != tc.wantCode {
				t.Fatalf("diagnostic=%+v, err=%v, want code %q", event, err, tc.wantCode)
			}
		})
	}
	if invalidRequests.Load() != 0 {
		t.Fatalf("invalid transform sent %d requests", invalidRequests.Load())
	}
}

func TestImageTransformRejectsInvalidParameters(t *testing.T) {
	key := base64.StdEncoding.EncodeToString([]byte("0123456789abcdef"))
	cases := []nativeImageTransform{
		{Mode: "unknown"},
		{Mode: "aes-cbc", Key: key, IV: "AAAA"},
		{Mode: "aes-cbc", Key: "_Q==", IV: key},
		{Mode: "aes-ctr", Key: "AAAA", IV: key},
		{Mode: "aes-gcm", Key: key, IV: key},
		{Mode: "base64", Key: key},
		{Mode: "xor", Key: key},
		{Mode: "xor", Key: key, Limit: 4097},
		{Mode: "xor", Limit: 1},
		{Mode: "xor", Key: base64.StdEncoding.EncodeToString(make([]byte, 33)), Limit: 1},
	}
	for i, transform := range cases {
		if _, err := transform.decoder(); !errors.Is(err, errInvalidImageTransform) {
			t.Errorf("case %d (%s) = %v, want invalid parameters", i, transform.Mode, err)
		}
	}
}

func TestImageTransformChainParameters(t *testing.T) {
	encode := base64.StdEncoding.EncodeToString
	key16, key24, key32 := encode(make([]byte, 16)), encode(make([]byte, 24)), encode(make([]byte, 32))
	cbc := func(key, iv string) string {
		return fmt.Sprintf(`{"mode":"aes-cbc","key":%q,"iv":%q}`, key, iv)
	}
	const base64Step = `{"mode":"base64"}`
	aes128 := cbc(key16, key16)
	steps := func(values ...string) json.RawMessage {
		return json.RawMessage("[" + strings.Join(values, ",") + "]")
	}
	for _, key := range []string{key16, key24, key32} {
		if _, err := (nativeImageTransform{Mode: "aes-cbc", Key: key, IV: key16}).decoder(); err != nil {
			t.Fatalf("legacy CBC key %q: %v", key, err)
		}
	}
	cases := map[string]nativeImageTransform{
		"null":             {Steps: json.RawMessage(`null`)},
		"object":           {Steps: json.RawMessage(`{"mode":"aes-cbc"}`)},
		"empty":            {Steps: steps()},
		"single":           {Steps: steps(aes128)},
		"three":            {Steps: steps(aes128, base64Step, base64Step)},
		"reverse-order":    {Steps: steps(base64Step, aes128)},
		"wrong-first-mode": {Steps: steps(`{"mode":"aes-ctr"}`, base64Step)},
		"wrong-last-mode":  {Steps: steps(aes128, `{"mode":"xor"}`)},
		"null-step":        {Steps: steps(aes128, `null`)},
		"nested-steps":     {Steps: steps(aes128, `{"mode":"base64","steps":[]}`)},
		"mixed-formats":    {Mode: "base64", Steps: steps(aes128, base64Step)},
		"top-level-key":    {Key: key16, Steps: steps(aes128, base64Step)},
		"base64-key":       {Steps: steps(aes128, fmt.Sprintf(`{"mode":"base64","key":%q}`, key16))},
		"bad-iv":           {Steps: steps(cbc(key16, "AAAA"), base64Step)},
		"bad-key":          {Steps: steps(cbc("AAAA", key16), base64Step)},
		"aes-192":          {Steps: steps(cbc(key24, key16), base64Step)},
		"aes-256":          {Steps: steps(cbc(key32, key16), base64Step)},
	}
	for name, transform := range cases {
		t.Run(name, func(t *testing.T) {
			if _, err := transform.decoder(); !errors.Is(err, errInvalidImageTransform) {
				t.Fatalf("decoder error = %v, want invalid parameters", err)
			}
		})
	}
}

func TestImageTransformStrictBase64(t *testing.T) {
	for _, valid := range []string{"YQ", "YQ=="} {
		got, err := decodeStrictImageBase64([]byte(valid))
		if err != nil || string(got) != "a" {
			t.Errorf("%q decoded to %q (%v)", valid, got, err)
		}
	}
	for _, invalid := range []string{"YQ=", "YQ===", "YR", "YR==", "YQ\n==", "YQ\r==", "YQ ==", "_w==", "-w=="} {
		if _, err := decodeStrictImageBase64([]byte(invalid)); !errors.Is(err, errInvalidTransformedImage) {
			t.Errorf("%q = %v, want invalid Base64", invalid, err)
		}
	}
}
