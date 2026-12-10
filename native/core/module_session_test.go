package core

import (
	"context"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func sessionTestProvider(t *testing.T, host Host, manifestFields string) *jsProvider {
	t.Helper()
	manifest := `{"id":"sessionfixture","name":"Session","runtime":"js","api":1,"adult":false,"hosts":["127.0.0.1","*.example.test","example.test"]` + manifestFields + `}`
	module, err := parseModule([]byte(manifest), []byte(`module.exports = {
	  run(address, text, cookie, follow) {
	    if (text) return host.fetchText({url: address, cookie}).body;
	    return host.fetch({url: address, headers: cookie ? {Cookie: cookie} : {}, followRedirects: follow}).body;
	  },
	  remember(address) { host.rememberSite(address); return host.preferredSite(); },
	  preferred() { return host.preferredSite(); }
	};`))
	if err != nil {
		t.Fatal(err)
	}
	return module.provider(host).(*jsProvider)
}

func TestModuleSessionSharesFetchAndTextWithinOneOrigin(t *testing.T) {
	other := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		fmt.Fprint(w, r.Header.Get("Cookie"))
	}))
	defer other.Close()
	origin := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/start":
			http.SetCookie(w, &http.Cookie{Name: "session", Value: "saved", Path: "/"})
			http.Redirect(w, r, "/echo", http.StatusFound)
		case "/other":
			http.Redirect(w, r, other.URL, http.StatusFound)
		default:
			fmt.Fprint(w, r.Header.Get("Cookie"))
		}
	}))
	defer origin.Close()
	d := &Downloader{client: origin.Client(), limiter: newRequestLimiter(1, 0)}
	enabled := sessionTestProvider(t, d, `,"sessionCookies":true`)
	otherProvider := sessionTestProvider(t, d, `,"sessionCookies":true`)
	legacy := sessionTestProvider(t, d, ``)
	for _, tc := range []struct {
		label    string
		provider *jsProvider
		address  string
		text     bool
		cookie   string
		follow   bool
		want     string
	}{
		{"same origin redirect", enabled, origin.URL + "/start", false, "", false, "session=saved"},
		{"fetchText shares jar", enabled, origin.URL + "/echo", true, "", false, "session=saved"},
		{"explicit cookie takes precedence", enabled, origin.URL + "/echo", false, "session=explicit", false, "session=explicit"},
		{"different origin", enabled, other.URL, false, "", false, ""},
		{"redirect drops explicit cookie", enabled, origin.URL + "/other", false, "session=explicit", true, ""},
		{"different provider instance", otherProvider, origin.URL + "/echo", true, "", false, ""},
		{"legacy does not save cookies", legacy, origin.URL + "/start", false, "", false, ""},
	} {
		t.Run(tc.label, func(t *testing.T) {
			var got string
			if err := tc.provider.call(context.Background(), "run", &got, tc.address, tc.text, tc.cookie, tc.follow); err != nil || got != tc.want {
				t.Fatalf("got %q, %v; want %q", got, err, tc.want)
			}
		})
	}
}

func TestModuleRememberSiteKeepsManifestScopeAndInstance(t *testing.T) {
	host := &Downloader{}
	p := sessionTestProvider(t, host, `,"hostRotation":true`)
	ctx := context.Background()
	var got string
	want := "https://new.example.test"
	if err := p.call(ctx, "remember", &got, "https://NEW.example.test/example?q=1"); err != nil || got != want {
		t.Fatalf("got %q, %v; want %q", got, err, want)
	}
	for _, raw := range []string{"https://evil.test", "https://111.111.111.111", "https://127.0.0.1", "https://new.example.test:443", "https://*.example.test", "https://user@new.example.test"} {
		if err := p.call(ctx, "remember", &got, raw); err == nil || p.preferredSite() != want {
			t.Fatalf("remember %s = %v, current %s", raw, err, p.preferredSite())
		}
	}
	if _, err := p.allowedAddress("https://evil.test/stream"); err == nil || !strings.Contains(err.Error(), "未声明") {
		t.Fatalf("unlisted address = %v", err)
	}
	other := sessionTestProvider(t, host, `,"hostRotation":true`)
	if other.preferredSite() != "" || host.PreferredSite("sessionfixture") != "" {
		t.Fatal("remembered site leaked outside module instance")
	}
	legacy := sessionTestProvider(t, host, ``)
	if err := legacy.call(ctx, "remember", &got, want); err == nil {
		t.Fatal("legacy module remembered a site without opting in")
	}
}
