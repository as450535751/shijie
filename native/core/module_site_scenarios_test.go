package core

import (
	"context"
	"errors"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

const siteFlexibleScript = `
exports.sitePublishPage = function() { return "https://publish.example.org/list" }
exports.siteCandidates = function(page, text) {
  return text.split(" ").filter(function(x) { return x.length > 0 })
}
exports.siteVerify = function(address, text) { return text === "sample home" }
function read(term) {
  const base = host.preferredSite() || "https://old.example.org"
  const response = host.fetch({url:base+"/read?q="+encodeURIComponent(term), siteRequest:true, anyStatus:true})
  if (response.status !== 200 || response.body !== "sample list") throw Error("failed")
  return {items:[{id:host.dramaId("item"), title:term}]}
}
exports.search = function(page, term) { return read(term) }
exports.catalogPage = function(page, category) { return read(category || "sample") }
`

type siteProviderStub struct{ descriptor SourceDescriptor }

func (s siteProviderStub) Descriptor() SourceDescriptor                       { return s.descriptor }
func (siteProviderStub) Categories(context.Context, bool) ([]Category, error) { return nil, nil }
func (siteProviderStub) CatalogPage(context.Context, int, string) ([]Drama, bool, error) {
	return nil, false, nil
}
func (siteProviderStub) Detail(context.Context, string) (Drama, []Chapter, error) {
	return Drama{}, nil, nil
}
func (siteProviderStub) ResolveMedia(context.Context, Task) (ProviderMedia, error) {
	return ProviderMedia{}, nil
}

type siteCounters struct {
	mu     sync.Mutex
	counts map[string]int
}

func (c *siteCounters) add(key string) {
	c.mu.Lock()
	if c.counts == nil {
		c.counts = map[string]int{}
	}
	c.counts[key]++
	c.mu.Unlock()
}
func (c *siteCounters) get(key string) int {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.counts[key]
}

func siteDeferred() chan struct{} { return make(chan struct{}) }

func TestAutoSiteRecoveryDiscoveryPriority(t *testing.T) {
	counts := &siteCounters{}
	Register(SourceDescriptor{ID: "other-owner", Name: "Other", StaticHosts: []string{"other.example.org"}}, func(Host) Provider { return siteProviderStub{} })
	t.Cleanup(func() { Unregister("other-owner") })
	m := testSiteManifest()
	m["hosts"] = []string{"old.example.org", "publish.example.org", "pages.example.org", "bad.example.org", "good.example.org", "other.example.org", "mirror.example.org"}
	m["autoSiteRecovery"].(map[string]any)["publishPages"] = []string{testPage, "https://pages.example.org/feed"}
	m["autoSiteRecovery"].(map[string]any)["probeConcurrency"] = 2
	code := strings.Replace(siteFlexibleScript, `exports.siteCandidates = function(page, text) {
  return text.split(" ").filter(function(x) { return x.length > 0 })
}`, `exports.siteCandidates = function(page, text) {
  if (page.indexOf("pages.example.org") < 0) return []
  return ["https://publish.example.org","https://old.example.org","https://bad.example.org","https://good.example.org","https://good.example.org","https://unlisted.example.org","https://other.example.org","http://bad.example.org","ftp://bad.example.org"]
}`, 1)
	s := newTestSiteRuntime(t, m, code)
	s.set(t, true)
	s.respond = func(r *http.Request) (*http.Response, error) {
		host := r.URL.Hostname()
		counts.add(host + r.URL.Path)
		switch host {
		case "old.example.org", "mirror.example.org":
			return nil, &net.DNSError{IsNotFound: true}
		case "publish.example.org":
			return testSiteResponse(r, 503, "sample busy")
		case "pages.example.org":
			return testSiteResponse(r, 200, testNewSite+" https://publish.example.org/ https://old.example.org/ https://bad.example.org/ https://good.example.org/ https://other.example.org/")
		case "bad.example.org":
			return testSiteResponse(r, 200, "sample wrong")
		case "good.example.org":
			if r.URL.Path == "/" {
				return testSiteResponse(r, 200, "sample home")
			}
			return testSiteResponse(r, 200, "sample list")
		default:
			return nil, errors.New("unexpected site")
		}
	}
	items, _, err := s.p.Search(t.Context(), 1, "order")
	if err != nil || len(items) != 1 || items[0].Title != "order" {
		t.Fatal("ordered recovery")
	}
	status, err := s.p.siteStatus(t.Context())
	if err != nil {
		t.Fatal("status")
	}
	if status.(map[string]any)["publishPage"] != testPage {
		t.Fatal("publish priority")
	}
	policy := testSitePolicy(t, status)
	if policy["activeSite"] != "https://good.example.org" || policy["enabled"] != true {
		t.Fatal("active state")
	}
	for _, key := range []string{"bad.example.org/", "good.example.org/", "pages.example.org/feed", "publish.example.org/list", "good.example.org/read"} {
		if counts.get(key) != 1 {
			t.Errorf("visit %s", strings.Split(key, "/")[0])
		}
	}
	for _, key := range []string{"old.example.org/", "other.example.org/", "unlisted.example.org/", "mirror.example.org/"} {
		if counts.get(key) != 0 {
			t.Errorf("excluded site %s", strings.Split(key, "/")[0])
		}
	}
	if s.p.preferredSite() != "https://good.example.org" || s.policy(t)["activeSite"] != "https://good.example.org" {
		t.Fatal("preferred")
	}
}

func TestAutoSiteRecoveryDiscoveryLimitAndCooldown(t *testing.T) {
	counts := &siteCounters{}
	m := testSiteManifest()
	hosts := []string{"old.example.org", "publish.example.org", "pages.example.org"}
	var candidates []string
	for i := 1; i <= 8; i++ {
		host := string(rune('a'+i)) + string(rune('a'+i)) + ".example.org"
		hosts = append(hosts, host)
		candidates = append(candidates, "https://"+host)
	}
	m["hosts"] = hosts
	m["autoSiteRecovery"].(map[string]any)["publishPages"] = []string{testPage, "https://pages.example.org/feed"}
	m["autoSiteRecovery"].(map[string]any)["failureThreshold"] = 1
	m["autoSiteRecovery"].(map[string]any)["cooldownSeconds"] = 60
	code := strings.Replace(siteFlexibleScript, `exports.siteCandidates = function(page, text) {
  return text.split(" ").filter(function(x) { return x.length > 0 })
}`, `exports.siteCandidates = function(page, text) {
  return page.indexOf("publish.example.org") >= 0 ? text.split(" ") : ["https://ee.example.org","https://ff.example.org","https://gg.example.org","https://hh.example.org"]
}`, 1)
	s := newTestSiteRuntime(t, m, code)
	s.set(t, true)
	firstPage := strings.Join(candidates[:4], " ") + " " + candidates[0] + " https://publish.example.org/ https://old.example.org/"
	secondPage := "https://ee.example.org https://ff.example.org https://gg.example.org https://hh.example.org"
	s.respond = func(r *http.Request) (*http.Response, error) {
		counts.add(r.URL.Hostname() + r.URL.Path)
		switch r.URL.Hostname() {
		case "old.example.org":
			return nil, &net.DNSError{IsNotFound: true}
		case "publish.example.org":
			return testSiteResponse(r, 200, firstPage)
		case "pages.example.org":
			return testSiteResponse(r, 200, secondPage)
		}
		return testSiteResponse(r, 200, "sample wrong")
	}
	for i := 0; i < 2; i++ {
		if _, _, err := s.p.Search(t.Context(), 1, "none"); err == nil {
			t.Fatal("no candidate")
		}
	}
	probes := 0
	for _, host := range hosts[3:] {
		probes += counts.get(host + "/")
	}
	if probes != 6 || counts.get("pages.example.org/feed") != 1 {
		t.Fatal("six unique candidates")
	}
	if counts.get("publish.example.org/list") != 1 {
		t.Fatal("cooldown discovery")
	}
	if s.p.currentSite() != "" || s.policy(t)["activeSite"] != "" {
		t.Fatal("no unsafe commit")
	}
	s.p.recovery.mu.Lock()
	s.p.recovery.after = time.Time{}
	s.p.recovery.mu.Unlock()
	s.respond = func(r *http.Request) (*http.Response, error) {
		counts.add(r.URL.Hostname() + r.URL.Path)
		if r.URL.Hostname() == "old.example.org" {
			return nil, &net.DNSError{IsNotFound: true}
		}
		return testSiteDefault(r)
	}
	if _, _, err := s.p.Search(t.Context(), 1, "next"); err != nil {
		t.Fatal("after cooldown")
	}
	if got := counts.get("publish.example.org/list"); got != 2 {
		t.Fatalf("retry discovery %d", got)
	}
}

func TestAutoSiteRecoveryProbeConcurrency(t *testing.T) {
	m := testSiteManifest()
	m["hosts"] = []string{"old.example.org", "publish.example.org", "aa.example.org", "bb.example.org", "cc.example.org"}
	m["autoSiteRecovery"].(map[string]any)["probeConcurrency"] = 2
	m["autoSiteRecovery"].(map[string]any)["failureThreshold"] = 1
	code := strings.Replace(siteFlexibleScript, `exports.siteCandidates = function(page, text) {
  return text.split(" ").filter(function(x) { return x.length > 0 })
}`, `exports.siteCandidates = function(page, text) { return ["https://aa.example.org","https://bb.example.org","https://cc.example.org"] }`, 1)
	s := newTestSiteRuntime(t, m, code)
	s.set(t, true)
	started := make(chan string, 3)
	release := siteDeferred()
	var active, max atomic.Int32
	s.respond = func(r *http.Request) (*http.Response, error) {
		host := r.URL.Hostname()
		if host == "old.example.org" {
			return nil, &net.DNSError{IsNotFound: true}
		}
		if host == "publish.example.org" {
			return testSiteResponse(r, 200, "https://aa.example.org https://bb.example.org https://cc.example.org")
		}
		current := active.Add(1)
		for {
			old := max.Load()
			if current <= old || max.CompareAndSwap(old, current) {
				break
			}
		}
		started <- host
		select {
		case <-release:
		case <-r.Context().Done():
		}
		active.Add(-1)
		return testSiteResponse(r, 200, "sample wrong")
	}
	done := make(chan error, 1)
	go func() { _, _, err := s.p.Search(context.Background(), 1, "probe"); done <- err }()
	for i := 0; i < 2; i++ {
		select {
		case <-started:
		case <-time.After(2 * time.Second):
			t.Fatal("probe start")
		}
	}
	select {
	case <-started:
		t.Fatal("probe concurrency")
	case <-time.After(80 * time.Millisecond):
	}
	if max.Load() != 2 {
		t.Fatal("parallel probes")
	}
	close(release)
	select {
	case err := <-done:
		if err == nil {
			t.Fatal("probe failure")
		}
	case <-time.After(3 * time.Second):
		t.Fatal("probe completion")
	}
	if active.Load() != 0 {
		t.Fatal("probe release")
	}
}

func TestAutoSiteRecoveryTrialIsolation(t *testing.T) {
	counts := &siteCounters{}
	m := testSiteManifest()
	m["dynamicHosts"] = map[string]any{"mode": "follow", "max": 2, "httpsOnly": true}
	code := `
exports.siteVerify = function(address, text) { return text.indexOf("sample home") >= 0 }
exports.siteCandidates = function(page, text) { return ["https://new.example.org"] }
function read(term) {
  const trial = host.siteTrial()
  const base = host.preferredSite() || "https://old.example.org"
  if (trial) {
    if (!trial || base !== "https://new.example.org") throw Error("candidate")
    if (host.loadState("trial") !== "") throw Error("state")
    if (host.cacheGet("trial") !== null) throw Error("cache")
    host.cacheSet("trial", "write", 0)
    host.saveState("trial", "write")
    host.rememberSite("https://mirror.example.org")
    host.reportProgress([])
    if (host.loadState("trial") !== "") throw Error("state")
  }
  const response = host.fetch({url:base+"/read?q="+encodeURIComponent(term), siteRequest:true, anyStatus:true})
  if (response.status !== 200 || response.body !== "sample list") throw Error("failed")
  return {items:[{id:host.dramaId(term), title:trial ? "trial" : "normal"}]}
}
exports.search = function(page, term) { return read(term) }
exports.catalogPage = function(page, category) { return read(category || "sample") }
`
	s := newTestSiteRuntime(t, m, code)
	s.set(t, true)
	s.respond = func(r *http.Request) (*http.Response, error) {
		counts.add(r.URL.Hostname() + r.URL.Path)
		switch r.URL.Hostname() {
		case "old.example.org":
			counts.add("old-request")
			return nil, &net.DNSError{IsNotFound: true}
		case "publish.example.org":
			return testSiteResponse(r, 200, "https://new.example.org")
		case "new.example.org":
			if r.URL.Path == "/" {
				resp, _ := testSiteResponse(r, 200, "sample home https://assets.example.net/a.jpg")
				resp.Header.Set("Content-Type", "text/html")
				return resp, nil
			}
			return testSiteResponse(r, 200, "sample list")
		}
		return nil, errors.New("unexpected")
	}
	items, _, err := s.p.Search(t.Context(), 1, "isolated")
	if err != nil || len(items) != 1 || items[0].Title != "trial" {
		t.Fatal("trial result")
	}
	if s.downloader.PreferredSite(testSiteID) != "" || s.p.module.dynamicHostsSnapshot() != nil {
		t.Fatal("trial side effects")
	}
	if data, err := s.downloader.LoadState(moduleStatePrefix + testSiteID + "-trial"); err != nil || len(data) != 0 {
		t.Fatal("trial module state")
	}
	if _, err := os.Stat(filepath.Join(s.downloader.cfg.dataDir, ".dynamic-hosts")); err == nil {
		t.Fatal("trial dynamic hosts")
	}
	if counts.get("new.example.org/") != 1 || counts.get("old-request") != 1 {
		t.Fatal("source isolation")
	}
	items, _, err = s.p.Search(t.Context(), 1, "later")
	if err != nil || items[0].Title != "normal" {
		t.Fatal("normal result")
	}
	if counts.get("old-request") != 1 || counts.get("new.example.org/read") != 2 {
		t.Fatal("normal source")
	}
	if s.downloader.PreferredSite(testSiteID) != "" || s.p.module.dynamicHostsSnapshot() != nil {
		t.Fatal("normal side effects")
	}
}

func TestAutoSiteRecoveryUnsafeTrialPreparesNextRead(t *testing.T) {
	counts := &siteCounters{}
	m := testSiteManifest()
	m["hosts"] = append(m["hosts"].([]string), "parser.example.org", "media.example.org")
	code := `
exports.siteVerify = function(address, text) { return text === "sample home" }
exports.siteCandidates = function(page, text) { return ["https://new.example.org"] }
function get(term) {
  const base = host.preferredSite() || "https://old.example.org"
  const response = host.fetch({url:base+"/read?q="+encodeURIComponent(term), siteRequest:true})
  if (response.status !== 200 || response.body !== "sample list") throw Error("failed")
  const parsed = host.fetch({url:"https://parser.example.org/sample", headers:{Referer:base+"/"}})
  if (parsed.status !== 200 || parsed.body !== "sample parser") throw Error("parser")
  return {url:"https://media.example.org/sample.m3u8"}
}
exports.resolveMedia = function(task) { return get(task.chapter.id) }
exports.search = function(page, term) { return get(term) }
exports.catalogPage = function(page, category) {
  const response = host.fetch({url:host.preferredSite()+"/read?q=catalog", siteRequest:true})
  if (response.status !== 200 || response.body !== "sample list") throw Error("failed")
  return {items:[{id:host.dramaId("site"), title:"site"}]}
}
`
	s := newTestSiteRuntime(t, m, code)
	s.set(t, true)
	s.respond = func(r *http.Request) (*http.Response, error) {
		counts.add(r.URL.Hostname() + r.URL.Path)
		switch r.URL.Hostname() {
		case "old.example.org":
			counts.add("old-request")
			return nil, &net.DNSError{IsNotFound: true}
		case "publish.example.org":
			return testSiteResponse(r, 200, "https://new.example.org")
		case "new.example.org":
			if r.URL.Path == "/" {
				return testSiteResponse(r, 200, "sample home")
			}
			return testSiteResponse(r, 200, "sample list")
		case "parser.example.org":
			return testSiteResponse(r, 200, "sample parser")
		}
		return nil, errors.New("unexpected")
	}
	task := Task{DramaID: testSiteID + ":drama", Chapter: Chapter{ID: testSiteID + ":drama:one", Source: testSiteID}}
	if _, err := s.p.ResolveMedia(t.Context(), task); err == nil {
		t.Fatal("unsafe current result")
	}
	if counts.get("parser.example.org/sample") != 0 {
		t.Fatal("parser replayed in trial")
	}
	if counts.get("new.example.org/") != 1 || counts.get("new.example.org/read") != 2 {
		t.Fatal("read-only validation")
	}
	if s.policy(t)["activeSite"] != testNewSite || s.p.preferredSite() != testNewSite {
		t.Fatal("next visit candidate")
	}
	if _, err := s.p.ResolveMedia(t.Context(), task); err != nil {
		t.Fatal("next resolve")
	}
	if counts.get("parser.example.org/sample") != 1 || counts.get("new.example.org/read") != 3 {
		t.Fatal("normal resolve")
	}
}

func TestAutoSiteRecoveryFetchTextAndMovedSignal(t *testing.T) {
	counts := &siteCounters{}
	code := `
exports.siteVerify = function(address, text) { return text === "sample home" }
exports.siteCandidates = function(page, text) { return ["https://new.example.org"] }
exports.search = function(page, term) {
  const base = host.preferredSite() || "https://old.example.org"
  const response = host.fetchText({url:base+"/read?q="+encodeURIComponent(term), siteRequest:true})
  if (response.body !== "sample list") throw {message:"moved", siteMoved:true}
  return {items:[{id:host.dramaId(term), title:response.url}]}
}
exports.catalogPage = function() { return {items:[]} }
`
	s := newTestSiteRuntime(t, testSiteManifest(), code)
	s.set(t, true)
	s.respond = func(r *http.Request) (*http.Response, error) {
		counts.add(r.URL.Hostname() + r.URL.Path)
		switch r.URL.Hostname() {
		case "old.example.org":
			return testSiteResponse(r, 200, "sample moved")
		case "publish.example.org":
			return testSiteResponse(r, 200, "https://new.example.org")
		case "new.example.org":
			if r.URL.Path == "/" {
				return testSiteResponse(r, 200, "sample home")
			}
			return testSiteResponse(r, 200, "sample list")
		}
		return nil, errors.New("unexpected")
	}
	items, _, err := s.p.Search(t.Context(), 1, "moved")
	if err != nil || len(items) != 1 || items[0].Title != "https://new.example.org/read?q=moved" {
		t.Fatal("fetchText recovery")
	}
	if s.discovered.Load() != 1 || s.probed.Load() != 1 || s.reads.Load() != 1 || s.p.preferredSite() != testNewSite {
		t.Fatal("moved signal state")
	}
}
