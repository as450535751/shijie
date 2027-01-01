package core

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"syscall"
	"testing"
	"time"
)

const (
	testSiteID  = "sample-recovery"
	testPage    = "https://publish.example.org/list"
	testOldSite = "https://old.example.org"
	testNewSite = "https://new.example.org"
	testScript  = `
exports.sitePublishPage = function() { return "https://publish.example.org/list" }
exports.siteCandidates = function(page, text) { return text.split(" ") }
exports.siteVerify = function(address, text) { return text === "sample home" }
function read(term) {
    const url = (host.preferredSite() || "https://old.example.org") + "/read?q=" + encodeURIComponent(term)
    try {
        const response = host.fetch({url:url, siteRequest:true, anyStatus:true})
        if (response.status !== 200 || response.body !== "sample list") throw Error("failed")
    } catch (_) { throw Error("again") }
    return {items:[{id:host.dramaId("item"), title:term}]}
}
exports.search = function(page, term) { return read(term) }
exports.catalogPage = function(page, category) { return read(category || "sample") }
`
)

func testSiteManifest() map[string]any {
	return map[string]any{
		"id": testSiteID, "name": "Sample", "api": 1, "runtime": "js", "adult": false, "version": "1",
		"baseUrl": testOldSite, "hosts": []string{"old.example.org", "publish.example.org", "mirror.example.org"},
		"capabilities": []string{"search"}, "hostRotation": true, "noHostRotation": true,
		"autoSiteRecovery": map[string]any{"enabled": true, "publishPages": []string{testPage}},
	}
}

func testSiteJSON(t *testing.T, value any) []byte {
	t.Helper()
	data, err := json.Marshal(value)
	if err != nil {
		t.Fatal("encode")
	}
	return data
}

type testSiteTransport func(*http.Request) (*http.Response, error)

func (f testSiteTransport) RoundTrip(r *http.Request) (*http.Response, error) { return f(r) }

func testSiteResponse(r *http.Request, status int, body string) (*http.Response, error) {
	return &http.Response{Request: r, StatusCode: status, Header: make(http.Header), Body: io.NopCloser(strings.NewReader(body))}, nil
}

type testSiteRuntime struct {
	*nativeEngine
	p          *jsProvider
	discovered atomic.Int32
	probed     atomic.Int32
	reads      atomic.Int32
	original   atomic.Int32
	respond    testSiteTransport
}

func (s *testSiteRuntime) serve(r *http.Request) (*http.Response, error) {
	switch r.URL.Hostname() {
	case "old.example.org", "mirror.example.org":
		s.original.Add(1)
	case "publish.example.org":
		s.discovered.Add(1)
	default:
		if r.URL.Path == "/" {
			s.probed.Add(1)
		} else {
			s.reads.Add(1)
		}
	}
	if s.respond != nil {
		return s.respond(r)
	}
	return testSiteDefault(r)
}

func testSiteDefault(r *http.Request) (*http.Response, error) {
	switch r.URL.Hostname() {
	case "old.example.org", "mirror.example.org":
		return nil, &net.DNSError{IsNotFound: true}
	case "publish.example.org":
		return testSiteResponse(r, 200, testNewSite)
	case "new.example.org":
		if r.URL.Path == "/" {
			return testSiteResponse(r, 200, "sample home")
		}
		return testSiteResponse(r, 200, "sample list")
	}
	return nil, errors.New("unexpected request")
}

func newTestSiteRuntime(t *testing.T, manifest map[string]any, code string) *testSiteRuntime {
	t.Helper()
	dir := t.TempDir()
	s := &testSiteRuntime{}
	client := &http.Client{Transport: testSiteTransport(s.serve), CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
	d := &Downloader{cfg: Config{dataDir: dir, cacheDir: dir, Retries: 1}, client: client, limiter: newRequestLimiter(3, 0)}
	d.siteGrantOnce.Do(func() { d.siteGrant = client })
	s.nativeEngine = &nativeEngine{downloader: d, directory: dir, cacheDirectory: dir}
	d.siteChanged = s.nativeEngine.siteChanged
	raw := testSiteJSON(t, manifest)
	mod, err := parseModule(raw, []byte(code))
	if err != nil {
		t.Fatal("parse")
	}
	if registeredProviderSource(testSiteID) {
		t.Fatal("registration conflict")
	}
	loadedModules.Lock()
	err = d.writeModuleLocked(testSiteID, raw, []byte(code))
	if err == nil {
		d.replaceModuleLocked(mod)
	}
	loadedModules.Unlock()
	if err != nil {
		t.Fatal("install fixture")
	}
	t.Cleanup(func() {
		loadedModules.Lock()
		defer loadedModules.Unlock()
		Unregister(testSiteID)
		delete(loadedModules.ids, testSiteID)
	})
	s.p = s.provider(t)
	return s
}

func (s *testSiteRuntime) provider(t *testing.T) *jsProvider {
	t.Helper()
	provider, ok := s.downloader.provider(testSiteID)
	p, isJS := provider.(*jsProvider)
	if !ok || !isJS {
		t.Fatal("provider")
	}
	return p
}

func (s *testSiteRuntime) dispatch(input nativeInput) (any, error) {
	nativeState.Lock()
	previous := nativeState.engine
	nativeState.engine = s.nativeEngine
	nativeState.Unlock()
	defer func() { nativeState.Lock(); nativeState.engine = previous; nativeState.Unlock() }()
	return nativeDispatch(input)
}

func testSitePolicy(t *testing.T, data any) map[string]any {
	t.Helper()
	var decoded struct {
		Policy map[string]any `json:"autoSiteRecovery"`
	}
	if json.Unmarshal(testSiteJSON(t, data), &decoded) != nil || decoded.Policy == nil {
		t.Fatal("policy missing")
	}
	return decoded.Policy
}

func (s *testSiteRuntime) policy(t *testing.T) map[string]any {
	t.Helper()
	status, err := s.p.siteStatus(t.Context())
	if err != nil {
		t.Fatal("status")
	}
	return testSitePolicy(t, status)
}

func (s *testSiteRuntime) set(t *testing.T, enabled bool) {
	t.Helper()
	command := "disable"
	if enabled {
		command = "enable"
	}
	policy, ok := s.policy(t)["policyId"].(string)
	if !ok || policy == "" {
		t.Fatal("policy id")
	}
	data, err := s.dispatch(nativeInput{Action: "moduleSiteRecovery", Source: testSiteID, Command: command, Message: policy})
	if err != nil || testSitePolicy(t, data)["enabled"] != enabled {
		t.Fatal("permission")
	}
}

func TestAutoSiteRecoverySearch(t *testing.T) {
	s := newTestSiteRuntime(t, testSiteManifest(), testScript)
	if _, _, err := s.p.Search(t.Context(), 1, "first"); err == nil || s.discovered.Load() != 0 || s.original.Load() != 1 {
		t.Fatal("opt in")
	}
	s.set(t, true)
	items, _, err := s.p.Search(t.Context(), 1, "second")
	if err != nil || len(items) != 1 || items[0].Title != "second" || s.p.currentSite() != testNewSite ||
		s.discovered.Load() != 1 || s.probed.Load() != 1 || s.reads.Load() != 1 {
		t.Fatal("retry")
	}
	if _, _, err := s.p.Search(t.Context(), 1, "third"); err != nil || s.original.Load() != 2 || s.reads.Load() != 2 {
		t.Fatal("subsequent")
	}
	restart, err := readModule(filepath.Join(s.downloader.moduleRoot(), testSiteID))
	if err != nil || restart.provider(s.downloader).(*jsProvider).currentSite() != testNewSite {
		t.Fatal("restart")
	}
	s.set(t, false)
	if s.p.currentSite() != "" || s.policy(t)["enabled"] != false {
		t.Fatal("disable")
	}
}

func TestAutoSiteRecoveryManifest(t *testing.T) {
	for _, field := range []string{"enabled", "publishPages", "failureThreshold", "cooldownSeconds", "probeConcurrency"} {
		t.Run(field, func(t *testing.T) {
			m := testSiteManifest()
			m["autoSiteRecovery"].(map[string]any)[field] = 0
			if _, err := parseModule(testSiteJSON(t, m), []byte(testScript)); err == nil {
				t.Fatal("invalid declaration")
			}
		})
	}
}

func TestAutoSiteRecoveryManualDiskError(t *testing.T) {
	s := newTestSiteRuntime(t, testSiteManifest(), testScript)
	if s.p.saveSiteGrant(testOldSite) != nil {
		t.Fatal("pin")
	}
	original := s.downloader.cfg.dataDir
	s.downloader.cfg.dataDir = filepath.Join(original, "file")
	if os.WriteFile(s.downloader.cfg.dataDir, []byte("x"), 0600) != nil {
		t.Fatal("disk fixture")
	}
	defer func() { s.downloader.cfg.dataDir = original }()
	if s.p.saveSiteGrant(testNewSite) == nil || s.p.currentSite() != testOldSite {
		t.Error("failed pin")
	}
	if s.p.clearSiteGrant() == nil || s.p.currentSite() != testOldSite {
		t.Error("failed clear")
	}
}

func TestAutoSiteRecoveryPolicy(t *testing.T) {
	for _, tc := range []struct {
		name   string
		change func(map[string]any, map[string]any)
	}{
		{"null", func(m, c map[string]any) { m["autoSiteRecovery"] = nil }},
		{"rotation", func(m, c map[string]any) { m["hostRotation"] = false }},
		{"disabled", func(m, c map[string]any) { c["enabled"] = false }},
		{"wildcard", func(m, c map[string]any) { m["hosts"] = []string{"*.example.org"} }},
		{"tooMany", func(m, c map[string]any) { c["publishPages"] = []string{testPage, testPage, testPage, testPage} }},
		{"empty", func(m, c map[string]any) { c["publishPages"] = []string{} }},
		{"unknown", func(m, c map[string]any) { c["other"] = true }},
		{"fractional", func(m, c map[string]any) { c["probeConcurrency"] = 1.1 }},
		{"low", func(m, c map[string]any) { c["cooldownSeconds"] = 59 }},
		{"high", func(m, c map[string]any) { c["cooldownSeconds"] = 3601 }},
		{"nullOption", func(m, c map[string]any) { c["failureThreshold"] = nil }},
		{"limit", func(m, c map[string]any) { c["failureThreshold"] = 4 }},
		{"parallel", func(m, c map[string]any) { c["probeConcurrency"] = 4 }},
	} {
		t.Run(tc.name, func(t *testing.T) {
			m := testSiteManifest()
			tc.change(m, m["autoSiteRecovery"].(map[string]any))
			if _, err := parseModule(testSiteJSON(t, m), []byte(testScript)); err == nil {
				t.Fatal("accepted invalid policy")
			}
		})
	}
	for i, page := range []string{"http://publish.example.org", testPage + "?", testPage + "#", testPage + "/..", testPage + "/%2e", testPage + "/%252e",
		"https://publish.example.org:443", "https://x@publish.example.org", "https://publish.example.org/./list", "https://127.0.0.1", "https://local.lan", "https://local.internal", "https://[::1]", "https://co.uk", "https://publish.example.org:", "https://publish.example.org/../", "https://publish.example.org/a%5cb"} {
		m := testSiteManifest()
		m["hosts"] = []string{"publish.example.org", "127.0.0.1", "local.lan", "local.internal", "co.uk"}
		m["autoSiteRecovery"].(map[string]any)["publishPages"] = []string{page}
		if _, err := parseModule(testSiteJSON(t, m), []byte(testScript)); err == nil {
			t.Errorf("invalid page %d", i)
		}
	}
	for _, api := range []int{1, 2} {
		m := testSiteManifest()
		m["api"] = api
		m["autoSiteRecovery"].(map[string]any)["publishPages"] = []string{"HTTPS://PUBLISH.example.org/list", testPage}
		mod, err := parseModule(testSiteJSON(t, m), []byte(testScript))
		if err != nil {
			t.Fatal("valid policy")
		}
		cfg := mod.manifest.AutoSiteRecovery
		if len(cfg.PublishPages) != 1 || cfg.PublishPages[0] != testPage || cfg.FailureThreshold != 2 || cfg.CooldownSeconds != 300 || cfg.ProbeConcurrency != 3 {
			t.Fatal("policy defaults")
		}
	}
}

func TestAutoSiteRecoveryManagement(t *testing.T) {
	s := newTestSiteRuntime(t, testSiteManifest(), testScript)
	policy := s.policy(t)
	id, _ := policy["policyId"].(string)
	if id == "" || policy["enabled"] != false || policy["pinned"] != false || policy["activeSite"] != "" {
		t.Fatal("initial status")
	}
	for _, req := range []nativeInput{
		{Source: testSiteID, Message: "other", Command: "enable"},
		{Source: "missing", Message: id, Command: "enable"},
		{Source: testSiteID, Message: id, Command: "other"},
		{Source: testSiteID, Message: id, Command: "enable", URL: testNewSite},
		{Source: testSiteID, Message: id, Command: "enable", Action: "customAction"},
	} {
		if req.Action == "" {
			req.Action = "moduleSiteRecovery"
		}
		if _, err := s.dispatch(req); err == nil || s.policy(t)["enabled"] != false {
			t.Fatal("request validation")
		}
	}
	s.set(t, true)
	list, err := s.modules()
	if err != nil || len(list) != 1 || testSitePolicy(t, list[0])["enabled"] != true {
		t.Fatal("module list")
	}
	prepared, err := s.prepareModule(t.Context(), filepath.Join(s.downloader.moduleRoot(), testSiteID), "", "", false)
	if err != nil {
		t.Fatal("preview")
	}
	entry := prepared["modules"].([]nativeModuleInfo)[0]
	preview := testSitePolicy(t, entry)
	if preview["enabled"] != false || preview["policyId"] != id {
		t.Fatal("preview consent")
	}
	if _, err := s.p.siteActivate(t.Context(), testNewSite); err != nil {
		t.Fatal("manual activation")
	}
	if _, err := s.dispatch(nativeInput{Action: "moduleSiteRecovery", Source: testSiteID, Message: id, Command: "enable"}); err == nil {
		t.Fatal("pinned activation")
	}
	s.set(t, false)
	if s.p.currentSite() != testNewSite || s.policy(t)["pinned"] != true || s.policy(t)["activeSite"] != "" {
		t.Fatal("pin precedence")
	}
	if _, err := s.p.siteReset(t.Context()); err != nil || s.p.preferredSite() != "" || s.policy(t)["enabled"] != false {
		t.Fatal("reset")
	}
	s.set(t, true)
	manifest := string(testSiteJSON(t, testSiteManifest()))
	if _, err := s.moduleWrite(testSiteID, testScript+" ", manifest); err != nil {
		t.Fatal("edit")
	}
	s.p = s.provider(t)
	if s.policy(t)["enabled"] != false || s.policy(t)["policyId"] == id {
		t.Fatal("changed package")
	}
	if _, err := s.dispatch(nativeInput{Action: "moduleSiteRecovery", Source: testSiteID, Message: id, Command: "enable"}); err == nil {
		t.Fatal("stale policy")
	}
	if _, err := s.moduleRestore(testSiteID); err != nil {
		t.Fatal("restore")
	}
	s.p = s.provider(t)
	if s.policy(t)["enabled"] != false || s.policy(t)["policyId"] != id {
		t.Fatal("rollback consent")
	}
	s.set(t, true)
	if _, _, err := s.moduleStateKeys(s.p, true); err != nil || s.policy(t)["enabled"] != false {
		t.Fatal("clear state")
	}
	s.set(t, true)
	if _, err := s.uninstallModule(testSiteID); err != nil {
		t.Fatal("uninstall")
	}
	if data, err := s.downloader.LoadState(siteAccessKey(testSiteID)); err != nil || len(data) != 0 {
		t.Fatal("uninstall permission")
	}
	if _, err := s.installModule(entry.Token); err != nil {
		t.Fatal("reinstall")
	}
	s.p = s.provider(t)
	if s.policy(t)["enabled"] != false {
		t.Fatal("reinstall permission")
	}
}

func TestAutoSiteRecoveryLegacy(t *testing.T) {
	m := testSiteManifest()
	delete(m, "autoSiteRecovery")
	s := newTestSiteRuntime(t, m, testScript)
	d := s.downloader
	if d.SaveState(legacySiteKey(testSiteID), []byte(testNewSite)) != nil {
		t.Fatal("legacy setup")
	}
	p := s.p.module.provider(d).(*jsProvider)
	status, err := p.siteStatus(t.Context())
	if err != nil || p.preferredSite() != testNewSite || status.(map[string]any)["autoSiteRecovery"] != nil {
		t.Fatal("legacy access")
	}
	if p.clearSiteGrant() != nil || p.module.provider(d).(*jsProvider).preferredSite() != "" {
		t.Fatal("legacy clear")
	}
	if _, _, err := p.Search(t.Context(), 1, "legacy"); err == nil || s.discovered.Load() != 0 {
		t.Fatal("legacy opt out")
	}
}

func TestAutoSiteRecoveryFailureThreshold(t *testing.T) {
	for _, tc := range []struct {
		name    string
		status  int
		failure error
	}{
		{"timeout", 0, context.DeadlineExceeded},
		{"reset", 0, &net.OpError{Op: "dial", Net: "tcp", Err: syscall.ECONNRESET}},
		{"dnsTemporary", 0, &net.DNSError{IsTemporary: true}},
		{"gateway", 502, nil}, {"busy", 503, nil}, {"upstream", 504, nil},
	} {
		t.Run(tc.name, func(t *testing.T) {
			s := newTestSiteRuntime(t, testSiteManifest(), testScript)
			s.set(t, true)
			success := false
			s.respond = func(r *http.Request) (*http.Response, error) {
				if r.URL.Hostname() == "old.example.org" {
					if success {
						return testSiteResponse(r, 200, "sample list")
					}
					if tc.failure != nil {
						return nil, tc.failure
					}
					return testSiteResponse(r, tc.status, "")
				}
				return testSiteDefault(r)
			}
			for i := 0; i < 4; i++ {
				success = i == 1
				_, _, err := s.p.Search(t.Context(), 1, "item")
				if (err == nil) != (success || i == 3) || (s.discovered.Load() == 1) != (i == 3) {
					t.Fatalf("threshold %d", i)
				}
			}
		})
	}
}

func TestAutoSiteRecoveryExcluded(t *testing.T) {
	const sampleMarker = "sample"
	sampleHeaders, err := json.Marshal(map[string]string{"Cookie": sampleMarker})
	if err != nil {
		t.Fatal("test header encoding")
	}
	for _, tc := range []struct {
		name    string
		status  int
		failure error
		change  string
	}{
		{"login", 401, nil, ""}, {"forbidden", 403, nil, ""}, {"rate", 429, nil, ""}, {"notFound", 404, nil, ""},
		{"challenge", 200, nil, ""}, {"retryAfter", 503, nil, ""}, {"errorPage", 200, nil, ""},
		{"backoff", 0, &RequestBackoff{code: sourceServerCode, status: 503, until: time.Now().Add(time.Minute)}, ""},
		{"certificate", 0, sourceNetworkError{code: "source_tls_certificate"}, ""},
		{"offline", 0, errNetworkChanged, ""}, {"cancel", 0, context.Canceled, ""},
		{"post", 0, nil, `method:"POST",body:"sample"`}, {"binary", 0, nil, "binary:true"},
		{"untagged", 0, nil, "siteRequest:false"}, {"private", 0, nil, `headers:` + string(sampleHeaders) + ``},
		{"loginSignal", 0, nil, ""}, {"fakeMove", 0, nil, ""}, {"parser", 0, nil, ""}, {"playback", 0, nil, ""},
	} {
		t.Run(tc.name, func(t *testing.T) {
			m := testSiteManifest()
			m["autoSiteRecovery"].(map[string]any)["failureThreshold"] = 1
			code := strings.Replace(testScript, "anyStatus:true", "anyStatus:true,"+tc.change, 1)
			switch tc.name {
			case "loginSignal":
				code = strings.Replace(code, `throw Error("again")`, `throw {message:"login",loginRequired:true}`, 1)
			case "fakeMove":
				code = `exports.search=function(){throw {message:"redirect",siteMoved:true}}`
			case "parser":
				code = strings.Replace(code, "/read?q=", "/login?q=", 1)
			case "playback":
				code = strings.Replace(code, "/read?q=", "/stream.m3u8?q=", 1)
			}
			s := newTestSiteRuntime(t, m, code)
			s.set(t, true)
			s.respond = func(r *http.Request) (*http.Response, error) {
				if tc.failure != nil {
					return nil, tc.failure
				}
				if tc.status == 0 {
					return testSiteDefault(r)
				}
				resp, _ := testSiteResponse(r, tc.status, "wrong")
				if tc.name == "retryAfter" {
					resp.Header.Set("Retry-After", "60")
				}
				if tc.name == "challenge" {
					resp.Header.Set("Cf-Mitigated", "challenge")
				}
				return resp, nil
			}
			if _, _, err := s.p.Search(t.Context(), 1, sampleMarker); err == nil || s.discovered.Load() != 0 || s.p.currentSite() != "" {
				t.Fatal("unexpected recovery")
			}
		})
	}
}
