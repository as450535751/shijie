package core

import (
	"context"
	"encoding/json"
	"net/url"
	"strings"
	"testing"
	"time"
)

func TestSiteOriginNormalizesAndRejects(t *testing.T) {
	for _, invalid := range []string{
		"",
		"http://127.0.0.1",
		"https://192.168.1.1",
		"https://example.com:8443",
		"https://user@example.com",
		"ftp://example.com",
		"example.com",
	} {
		if _, err := siteOrigin(invalid); err == nil {
			t.Fatalf("siteOrigin(%q) should fail", invalid)
		}
	}
	for raw, want := range map[string]string{
		"https://example.com":    "https://example.com",
		"http://example.com":     "http://example.com",
		" https://EXAMPLE.com/ ": "https://example.com",
		"https://a.example.com/": "https://a.example.com",
	} {
		got, err := siteOrigin(raw)
		if err != nil || got != want {
			t.Fatalf("siteOrigin(%q) = %q, %v; want %q", raw, got, err, want)
		}
	}
}

func TestPublicDialContextRejectsLoopback(t *testing.T) {
	if _, err := publicDialContext(context.Background(), "tcp", "127.0.0.1:80"); err == nil {
		t.Fatal("publicDialContext should refuse loopback")
	}
}

func siteGrantTestProvider(t *testing.T, host Host, manifestFields string) *jsProvider {
	t.Helper()
	manifest := `{"id":"grantfixture","name":"Grant","runtime":"js","api":1,"adult":false,"hosts":["*.example.test","example.test"]` + manifestFields + `}`
	code := `module.exports = {
	  siteCandidates(publish, html) {
	    var found = [];
	    if (html.indexOf("candidate-a") >= 0) found.push("https://a.example.test");
	    if (html.indexOf("candidate-b") >= 0) found.push("https://b.example.test");
	    return found;
	  },
	  siteVerify(url, html) { return html.indexOf("GENUINE") >= 0; }
	};`
	module, err := parseModule([]byte(manifest), []byte(code))
	if err != nil {
		t.Fatal(err)
	}
	return module.provider(host).(*jsProvider)
}

func TestSiteEvalRestrictedFunctions(t *testing.T) {
	module, err := parseModule(
		[]byte(`{"id":"grantfixture","name":"Grant","runtime":"js","api":1,"adult":false,"hosts":["*.example.test"]}`),
		[]byte(`module.exports = {
		  siteCandidates(publish, html) { return ["https://a.example.test"]; },
		  siteVerify(url, html) { return html.indexOf("GENUINE") >= 0; }
		};`),
	)
	if err != nil {
		t.Fatal(err)
	}
	raw, err := module.siteEval(context.Background(), "siteCandidates", "https://pub.example.test/", "x")
	if err != nil {
		t.Fatal(err)
	}
	var sites []string
	if err := json.Unmarshal(raw, &sites); err != nil || len(sites) != 1 || sites[0] != "https://a.example.test" {
		t.Fatalf("siteCandidates = %s, %v", raw, err)
	}
	raw, err = module.siteEval(context.Background(), "siteVerify", "https://a.example.test/", "GENUINE")
	if err != nil || string(raw) != "true" {
		t.Fatalf("siteVerify = %s, %v", raw, err)
	}
	raw, err = module.siteEval(context.Background(), "siteVerify", "https://a.example.test/", "other")
	if err != nil || string(raw) != "false" {
		t.Fatalf("siteVerify negative = %s, %v", raw, err)
	}
}

func TestGrantSurvivesRememberSite(t *testing.T) {
	data := t.TempDir()
	p := siteGrantTestProvider(
		t,
		&Downloader{cfg: Config{dataDir: data}, limiter: newRequestLimiter(1, 0)},
		`,"hostRotation":true`,
	)
	grant := "https://granted.example.com"
	if err := p.saveSiteGrant(grant); err != nil {
		t.Fatal(err)
	}
	if err := p.rememberSite("https://a.example.test"); err != nil {
		t.Fatal(err)
	}
	if got := p.preferredSite(); got != grant {
		t.Fatalf("preferredSite = %q, want grant %q", got, grant)
	}
	address, _ := url.Parse("https://granted.example.com/api")
	if got, ok := p.grantedOrigin(address); !ok || got != grant {
		t.Fatalf("grantedOrigin = %q, %v", got, ok)
	}
}

func TestGrantedOriginScopedToAuthorizedSite(t *testing.T) {
	d := &Downloader{limiter: newRequestLimiter(1, 0)}
	p := siteGrantTestProvider(t, d, `,"hostRotation":true`)
	origin := "https://granted.example.com"
	p.grant.Store(&origin)
	address, _ := url.Parse("https://granted.example.com/api/list")
	if got, ok := p.grantedOrigin(address); !ok || got != origin {
		t.Fatalf("grantedOrigin = %q, %v", got, ok)
	}
	if _, err := p.allowedAddress("https://granted.example.com/api/list"); err != nil {
		t.Fatalf("granted host should pass: %v", err)
	}
	if _, err := p.allowedAddress("https://other.example.com/api/list"); err == nil {
		t.Fatal("unlisted host should still be rejected")
	}
}

func TestSiteGrantPersistenceAndReset(t *testing.T) {
	data := t.TempDir()
	engine := &nativeEngine{
		downloader:     &Downloader{cfg: Config{dataDir: data}, limiter: newRequestLimiter(1, 0)},
		cacheDirectory: t.TempDir(),
	}
	p := siteGrantTestProvider(t, engine.downloader, `,"hostRotation":true`)
	origin := "https://granted.example.test"
	if err := p.saveSiteGrant(origin); err != nil {
		t.Fatal(err)
	}
	reloaded := siteGrantTestProvider(t, engine.downloader, `,"hostRotation":true`)
	if got := reloaded.currentSite(); got != origin {
		t.Fatalf("persisted grant = %q, want %q", got, origin)
	}
	if err := reloaded.clearSiteGrant(); err != nil {
		t.Fatal(err)
	}
	cleared := siteGrantTestProvider(t, engine.downloader, `,"hostRotation":true`)
	if got := cleared.currentSite(); got != "" {
		t.Fatalf("cleared grant = %q", got)
	}
}

func TestSiteSameSiteIgnoresWWWVariant(t *testing.T) {
	for _, pair := range [][2]string{
		{"example.com", "www.example.com"},
		{"www.example.com", "example.com"},
		{"www.example.com", "www.example.com"},
	} {
		if !siteSameSite(pair[0], pair[1]) {
			t.Fatalf("siteSameSite(%q, %q) should be true", pair[0], pair[1])
		}
	}
	for _, pair := range [][2]string{
		{"example.com", "other.com"},
		{"example.com", "example.com.evil.net"},
		{"example.com", "wwwexample.com"},
		{"", "example.com"},
	} {
		if siteSameSite(pair[0], pair[1]) {
			t.Fatalf("siteSameSite(%q, %q) should be false", pair[0], pair[1])
		}
	}
}

func TestSiteGrantTimeoutsCoverSlowHandshake(t *testing.T) {
	// 慢握手的影视站不能被握手超时卡死：握手上限必须明显大于整体上限的一半，
	// 否则握手慢时用户只看到一句 deadline exceeded，不知道是站点慢还是站点死。
	if siteGrantHandshakeTimeout <= siteGrantTimeout/2 {
		t.Fatalf("handshake timeout %v should exceed half of overall %v",
			siteGrantHandshakeTimeout, siteGrantTimeout)
	}
	if siteGrantDialTimeout >= siteGrantHandshakeTimeout {
		t.Fatalf("dial timeout %v should stay below handshake timeout %v",
			siteGrantDialTimeout, siteGrantHandshakeTimeout)
	}
	if siteGrantEvalTimeout >= siteGrantTimeout {
		t.Fatalf("eval timeout %v should stay below overall timeout %v",
			siteGrantEvalTimeout, siteGrantTimeout)
	}
	if siteGrantTimeout != 20*time.Second {
		t.Fatalf("site grant timeout = %v, want 20s", siteGrantTimeout)
	}
	// 通道客户端的兜底上限必须宽于换源操作预算，否则模块自己给授权 origin 发请求时，
	// 会被客户端提前掐断，模块给的 timeoutMs 形同虚设。
	if siteGrantClientTimeout <= siteGrantTimeout {
		t.Fatalf("client timeout %v should exceed operation timeout %v",
			siteGrantClientTimeout, siteGrantTimeout)
	}
}

func TestSiteGrantRejectedWithoutHostRotation(t *testing.T) {
	p := siteGrantTestProvider(t, &Downloader{limiter: newRequestLimiter(1, 0)}, ``)
	if err := p.saveSiteGrant("https://granted.example.test"); err == nil {
		t.Fatal("saveSiteGrant should require hostRotation")
	}
	if got := p.currentSite(); got != "" {
		t.Fatalf("grant without hostRotation = %q", got)
	}
	if _, err := p.siteStatus(context.Background()); err != nil {
		t.Fatal(err)
	}
	if _, err := p.allowedAddress("https://granted.example.com/"); err == nil || !strings.Contains(err.Error(), "未声明") {
		t.Fatal("non-hostRotation module should not allow the grant")
	}
}
