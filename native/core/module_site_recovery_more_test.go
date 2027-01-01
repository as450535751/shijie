package core

import (
	"context"
	"encoding/json"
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

func siteBlockedHandler(s *testSiteRuntime, counts *siteCounters, started chan struct{}, release <-chan struct{}, checked *atomic.Bool) func(*http.Request) (*http.Response, error) {
	var once sync.Once
	return func(r *http.Request) (*http.Response, error) {
		if counts != nil {
			counts.add(r.URL.Hostname() + r.URL.Path)
		}
		switch r.URL.Hostname() {
		case "old.example.org":
			return nil, &net.DNSError{IsNotFound: true}
		case "publish.example.org":
			once.Do(func() {
				if started != nil {
					close(started)
				}
			})
			if release == nil {
				<-r.Context().Done()
				return nil, r.Context().Err()
			}
			select {
			case <-release:
			case <-r.Context().Done():
				return nil, r.Context().Err()
			}
			if checked != nil {
				checked.Store(true)
			}
			return testSiteResponse(r, 200, testNewSite)
		case "new.example.org":
			if r.URL.Path == "/" {
				return testSiteResponse(r, 200, "sample home")
			}
			return testSiteResponse(r, 200, "sample list")
		case "manual.example.org":
			return testSiteResponse(r, 200, "sample home")
		}
		return nil, errors.New("unexpected site")
	}
}

func TestAutoSiteRecoveryCancelAndPrecedence(t *testing.T) {
	t.Run("last waiter cancels discovery", func(t *testing.T) {
		counts := &siteCounters{}
		s := newTestSiteRuntime(t, testSiteManifest(), siteFlexibleScript)
		s.set(t, true)
		started := make(chan struct{})
		finished := make(chan struct{})
		s.respond = func(r *http.Request) (*http.Response, error) {
			if r.URL.Hostname() == "publish.example.org" {
				close(started)
				<-r.Context().Done()
				close(finished)
				return nil, r.Context().Err()
			}
			return siteBlockedHandler(s, counts, nil, nil, nil)(r)
		}
		ctx, cancel := context.WithCancel(context.Background())
		done := make(chan error, 1)
		go func() { _, _, err := s.p.Search(ctx, 1, "last"); done <- err }()
		select {
		case <-started:
		case <-time.After(2 * time.Second):
			t.Fatal("discovery start")
		}
		cancel()
		select {
		case err := <-done:
			if !errors.Is(err, context.Canceled) {
				t.Fatal("cancel result")
			}
		case <-time.After(2 * time.Second):
			t.Fatal("cancel return")
		}
		select {
		case <-finished:
		case <-time.After(2 * time.Second):
			t.Fatal("discovery stop")
		}
		if s.p.preferredSite() != "" || s.policy(t)["activeSite"] != "" {
			t.Fatal("cancel commit")
		}
		if counts.get("new.example.org/") != 0 {
			t.Fatal("cancel probe")
		}
	})
	t.Run("one waiter cancels another succeeds", func(t *testing.T) {
		counts := &siteCounters{}
		s := newTestSiteRuntime(t, testSiteManifest(), siteFlexibleScript)
		s.set(t, true)
		oldCalls := make(chan struct{}, 2)
		started := make(chan struct{})
		release := make(chan struct{})
		s.respond = func(r *http.Request) (*http.Response, error) {
			if r.URL.Hostname() == "old.example.org" {
				oldCalls <- struct{}{}
				return nil, &net.DNSError{IsNotFound: true}
			}
			if r.URL.Hostname() == "publish.example.org" {
				select {
				case <-started:
				default:
					close(started)
				}
				select {
				case <-release:
				case <-r.Context().Done():
					return nil, r.Context().Err()
				}
				return testSiteResponse(r, 200, testNewSite)
			}
			return siteBlockedHandler(s, counts, nil, nil, nil)(r)
		}
		ctx1, cancel1 := context.WithCancel(context.Background())
		done1 := make(chan error, 1)
		done2 := make(chan error, 1)
		var got TitleHolder
		go func() { _, _, err := s.p.Search(ctx1, 1, "first"); done1 <- err }()
		go func() {
			items, _, err := s.p.Search(context.Background(), 1, "second")
			if err == nil && len(items) == 1 {
				got.mu.Lock()
				got.value = items[0].Title
				got.mu.Unlock()
			}
			done2 <- err
		}()
		for i := 0; i < 2; i++ {
			select {
			case <-oldCalls:
			case <-time.After(2 * time.Second):
				t.Fatal("old calls")
			}
		}
		select {
		case <-started:
		case <-time.After(2 * time.Second):
			t.Fatal("flight start")
		}
		joined := false
		for deadline := time.Now().Add(2 * time.Second); time.Now().Before(deadline); {
			s.p.recovery.mu.Lock()
			if s.p.recovery.flight != nil && s.p.recovery.flight.waiters >= 2 {
				joined = true
			}
			s.p.recovery.mu.Unlock()
			if joined {
				break
			}
			time.Sleep(time.Millisecond)
		}
		if !joined {
			t.Fatal("both joined flight")
		}
		cancel1()
		select {
		case err := <-done1:
			if !errors.Is(err, context.Canceled) {
				t.Fatal("individual cancel")
			}
		case <-time.After(2 * time.Second):
			t.Fatal("first return")
		}
		close(release)
		select {
		case err := <-done2:
			if err != nil {
				t.Fatal("second result")
			}
		case <-time.After(2 * time.Second):
			t.Fatal("second return")
		}
		if got.value != "second" || s.p.preferredSite() != testNewSite || counts.get("new.example.org/") != 1 || counts.get("new.example.org/read") != 1 {
			t.Fatal("shared flight result")
		}
	})
	t.Run("manual switch discards discovery", func(t *testing.T) {
		counts := &siteCounters{}
		s := newTestSiteRuntime(t, testSiteManifest(), siteFlexibleScript)
		s.set(t, true)
		started := make(chan struct{})
		release := make(chan struct{})
		s.respond = siteBlockedHandler(s, counts, started, release, nil)
		done := make(chan error, 1)
		go func() { _, _, err := s.p.Search(context.Background(), 1, "manual"); done <- err }()
		select {
		case <-started:
		case <-time.After(2 * time.Second):
			t.Fatal("discovery start")
		}
		if _, err := s.p.siteActivate(t.Context(), "https://manual.example.org"); err != nil {
			t.Fatal("manual activate")
		}
		close(release)
		select {
		case err := <-done:
			if err == nil {
				t.Fatal("discarded result")
			}
		case <-time.After(2 * time.Second):
			t.Fatal("switch return")
		}
		policy := s.policy(t)
		if s.p.preferredSite() != "https://manual.example.org" || policy["pinned"] != true || policy["enabled"] != false || policy["activeSite"] != "" {
			t.Fatal("manual precedence")
		}
		if counts.get("new.example.org/") != 0 || counts.get("new.example.org/read") != 0 || counts.get("manual.example.org/") != 1 {
			t.Fatal("manual counts")
		}
		if _, err := s.p.siteStatus(t.Context()); err != nil {
			t.Fatal("status")
		}
	})
	t.Run("disable discards trial", func(t *testing.T) {
		counts := &siteCounters{}
		s := newTestSiteRuntime(t, testSiteManifest(), siteFlexibleScript)
		s.set(t, true)
		trialStarted := make(chan struct{})
		release := make(chan struct{})
		var once sync.Once
		s.respond = func(r *http.Request) (*http.Response, error) {
			counts.add(r.URL.Hostname() + r.URL.Path)
			switch r.URL.Hostname() {
			case "old.example.org":
				return nil, &net.DNSError{IsNotFound: true}
			case "publish.example.org":
				return testSiteResponse(r, 200, testNewSite)
			case "new.example.org":
				if r.URL.Path == "/" {
					return testSiteResponse(r, 200, "sample home")
				}
				once.Do(func() { close(trialStarted) })
				select {
				case <-release:
				case <-r.Context().Done():
					return nil, r.Context().Err()
				}
				return testSiteResponse(r, 200, "sample list")
			}
			return nil, errors.New("unexpected")
		}
		done := make(chan error, 1)
		go func() { _, _, err := s.p.Search(context.Background(), 1, "disable"); done <- err }()
		select {
		case <-trialStarted:
		case <-time.After(2 * time.Second):
			t.Fatal("trial start")
		}
		if _, err := s.dispatch(nativeInput{Action: "moduleSiteRecovery", Source: testSiteID, Command: "disable", Message: s.policy(t)["policyId"].(string)}); err != nil {
			t.Fatal("disable")
		}
		close(release)
		select {
		case err := <-done:
			if err == nil {
				t.Fatal("revoked result")
			}
		case <-time.After(2 * time.Second):
			t.Fatal("revoked return")
		}
		if s.p.preferredSite() != "" || s.policy(t)["activeSite"] != "" || s.policy(t)["enabled"] != false {
			t.Fatal("revoked state")
		}
		if counts.get("new.example.org/read") != 1 {
			t.Fatal("revoked trial count")
		}
	})
}

type TitleHolder struct {
	mu    sync.Mutex
	value string
}

func TestAutoSiteRecoveryPersistenceFailure(t *testing.T) {
	t.Run("enable persistence failure", func(t *testing.T) {
		s := newTestSiteRuntime(t, testSiteManifest(), testScript)
		dir := s.downloader.cfg.dataDir
		blocked := filepath.Join(t.TempDir(), "blocked")
		if err := os.WriteFile(blocked, []byte("x"), 0600); err != nil {
			t.Fatal("blocked path")
		}
		s.downloader.cfg.dataDir = blocked
		policy := s.policy(t)["policyId"].(string)
		if _, err := s.dispatch(nativeInput{Action: "moduleSiteRecovery", Source: testSiteID, Command: "enable", Message: policy}); err == nil {
			t.Fatal("enable write")
		}
		if s.policy(t)["enabled"] != false || s.p.preferredSite() != "" {
			t.Fatal("failed enable state")
		}
		s.downloader.cfg.dataDir = dir
		s.set(t, true)
	})
	t.Run("commit persistence failure", func(t *testing.T) {
		s := newTestSiteRuntime(t, testSiteManifest(), testScript)
		s.set(t, true)
		dir := s.downloader.cfg.dataDir
		blocked := filepath.Join(t.TempDir(), "blocked")
		if err := os.WriteFile(blocked, []byte("x"), 0600); err != nil {
			t.Fatal("blocked path")
		}
		s.downloader.cfg.dataDir = blocked
		if _, _, err := s.p.Search(t.Context(), 1, "write"); err == nil {
			t.Fatal("commit write")
		}
		policy := s.policy(t)
		if policy["activeSite"] != "" || s.p.preferredSite() != "" || policy["enabled"] != true {
			t.Fatal("failed commit state")
		}
		if s.discovered.Load() != 1 || s.reads.Load() != 1 {
			t.Fatal("failed commit counts")
		}
		s.downloader.cfg.dataDir = dir
		s.p.recovery.mu.Lock()
		s.p.recovery.after = time.Time{}
		s.p.recovery.mu.Unlock()
		items, _, err := s.p.Search(t.Context(), 1, "retry")
		if err != nil || len(items) != 1 || items[0].Title != "retry" || s.policy(t)["activeSite"] != testNewSite {
			t.Fatal("retry commit")
		}
	})
	t.Run("reset persistence failure keeps pin", func(t *testing.T) {
		s := newTestSiteRuntime(t, testSiteManifest(), testScript)
		if err := s.p.saveSiteGrant(testOldSite); err != nil {
			t.Fatal("pin")
		}
		dir := s.downloader.cfg.dataDir
		blocked := filepath.Join(t.TempDir(), "blocked")
		if err := os.WriteFile(blocked, []byte("x"), 0600); err != nil {
			t.Fatal("blocked path")
		}
		s.downloader.cfg.dataDir = blocked
		if _, err := s.p.siteReset(t.Context()); err == nil {
			t.Fatal("reset write")
		}
		if s.p.preferredSite() != testOldSite || s.policy(t)["pinned"] != true {
			t.Fatal("failed reset state")
		}
		s.downloader.cfg.dataDir = dir
		if _, err := s.p.siteReset(t.Context()); err != nil || s.p.preferredSite() != "" || s.policy(t)["pinned"] != false {
			t.Fatal("reset success")
		}
	})
}

func TestAutoSiteRecoveryConcurrentCalls(t *testing.T) {
	counts := &siteCounters{}
	s := newTestSiteRuntime(t, testSiteManifest(), testScript)
	s.set(t, true)
	release := make(chan struct{})
	var oldCalls atomic.Int32
	var once sync.Once
	s.respond = func(r *http.Request) (*http.Response, error) {
		counts.add(r.URL.Hostname() + r.URL.Path)
		switch r.URL.Hostname() {
		case "old.example.org":
			if oldCalls.Add(1) == int32(8) {
				once.Do(func() { close(release) })
			}
			return nil, &net.DNSError{IsNotFound: true}
		case "publish.example.org":
			select {
			case <-release:
			case <-r.Context().Done():
				return nil, r.Context().Err()
			}
			return testSiteResponse(r, 200, testNewSite)
		case "new.example.org":
			if r.URL.Path == "/" {
				return testSiteResponse(r, 200, "sample home")
			}
			return testSiteResponse(r, 200, "sample list")
		}
		return nil, errors.New("unexpected")
	}
	const calls = 8
	type result struct {
		title string
		err   error
	}
	results := make(chan result, calls)
	var wait sync.WaitGroup
	for i := 0; i < calls; i++ {
		query := string(rune('a' + i))
		wait.Add(1)
		go func() {
			defer wait.Done()
			items, _, err := s.p.Search(context.Background(), 1, query)
			title := ""
			if len(items) == 1 {
				title = items[0].Title
			}
			results <- result{title: title, err: err}
		}()
	}
	wait.Wait()
	close(results)
	seen := map[string]bool{}
	for row := range results {
		if row.err != nil || row.title == "" || seen[row.title] {
			t.Fatal("concurrent result")
		}
		seen[row.title] = true
	}
	if len(seen) != calls || s.discovered.Load() != 1 || counts.get("new.example.org/") != 1 || counts.get("new.example.org/read") != calls {
		t.Fatal("shared concurrent recovery")
	}
	if s.p.preferredSite() != testNewSite || s.policy(t)["activeSite"] != testNewSite {
		t.Fatal("concurrent commit")
	}
	if oldCalls.Load() != calls {
		t.Fatal("old request count")
	}
	if _, _, err := s.p.Search(t.Context(), 1, "after"); err != nil {
		t.Fatal("after concurrent")
	}
	if oldCalls.Load() != calls || counts.get("new.example.org/read") != calls+1 {
		t.Fatal("new source reuse")
	}
}

func TestAutoSiteRecoveryDetailAndResolve(t *testing.T) {
	code := `
exports.siteVerify = function(address, text) { return text === "sample home" }
exports.siteCandidates = function(page, text) { return ["https://new.example.org"] }
function read(path) {
  const base = host.preferredSite() || "https://old.example.org"
  const response = host.fetch({url:base+path, siteRequest:true, anyStatus:true})
  if (response.status !== 200 || response.body !== "sample list") throw Error("failed")
  return response
}
exports.catalogPage = function() { read("/read?q=catalog"); return {items:[{id:host.dramaId("site"),title:"site"}]} }
exports.search = function(page, term) { read("/read?q="+term); return {items:[{id:host.dramaId(term),title:term}]} }
exports.detail = function(id) { read("/read?q=detail"); return {drama:{id:host.dramaId(id),title:"detail"},chapters:[{id:host.chapterId(id,"one"),title:"one",videoUrl:"https://media.example.org/v.m3u8"}]} }
exports.resolveMedia = function(task) { read("/read?q=play"); return {url:"https://media.example.org/play.m3u8"} }
`
	for _, name := range []string{"detail", "resolve"} {
		t.Run(name, func(t *testing.T) {
			s := newTestSiteRuntime(t, testSiteManifest(), code)
			s.set(t, true)
			if name == "detail" {
				drama, chapters, err := s.p.Detail(t.Context(), "d1")
				if err != nil || drama.ID != testSiteID+":d1" || len(chapters) != 1 || chapters[0].ID != testSiteID+":d1:one" {
					t.Fatal("detail recovery")
				}
			} else {
				media, err := s.p.ResolveMedia(t.Context(), Task{DramaID: testSiteID + ":d1", Chapter: Chapter{ID: testSiteID + ":d1:one", Source: testSiteID}})
				if err != nil || media.URL != "https://media.example.org/play.m3u8" {
					t.Fatal("resolve recovery")
				}
			}
			if s.p.preferredSite() != testNewSite || s.discovered.Load() != 1 || s.probed.Load() != 1 || s.reads.Load() != 1 {
				t.Fatal("detail resolve state")
			}
		})
	}
}

func TestAutoSiteRecoveryEmptySearchAndPostTrial(t *testing.T) {
	t.Run("valid empty search", func(t *testing.T) {
		code := `
exports.siteVerify = function(address, text) { return text === "sample home" }
exports.siteCandidates = function(page, text) { return ["https://new.example.org"] }
function read(term) {
  const base=host.preferredSite()||"https://old.example.org"
  const response=host.fetch({url:base+"/read?q="+term,siteRequest:true})
  if(response.status!==200) throw Error("failed")
  if(response.body==="sample empty") return {items:[]}
  if(response.body!=="sample list") throw Error("failed")
  return {items:[{id:host.dramaId(term),title:term}]}
}
exports.search=function(page,term){return read(term)}
exports.catalogPage=function(page,category){return read(category||"sample")}
`
		s := newTestSiteRuntime(t, testSiteManifest(), code)
		s.set(t, true)
		s.respond = func(r *http.Request) (*http.Response, error) {
			switch r.URL.Hostname() {
			case "old.example.org":
				return nil, &net.DNSError{IsNotFound: true}
			case "publish.example.org":
				return testSiteResponse(r, 200, testNewSite)
			case "new.example.org":
				if r.URL.Path == "/" {
					return testSiteResponse(r, 200, "sample home")
				}
				if strings.Contains(r.URL.RawQuery, "q=empty") {
					return testSiteResponse(r, 200, "sample empty")
				}
				if r.URL.RawQuery == "q=" {
					return testSiteResponse(r, 200, "sample list")
				}
				return testSiteResponse(r, 200, "sample list")
			}
			return nil, errors.New("unexpected")
		}
		items, _, err := s.p.Search(t.Context(), 1, "empty")
		if err != nil || len(items) != 0 {
			t.Fatal("empty search return")
		}
		if s.p.preferredSite() != "" || s.policy(t)["activeSite"] != "" || s.discovered.Load() != 1 || s.reads.Load() != 1 {
			t.Fatal("empty search commit")
		}
		s.p.recovery.mu.Lock()
		s.p.recovery.after = time.Time{}
		s.p.recovery.mu.Unlock()
		s.respond = func(r *http.Request) (*http.Response, error) {
			switch r.URL.Hostname() {
			case "old.example.org":
				return nil, &net.DNSError{IsNotFound: true}
			case "publish.example.org":
				return testSiteResponse(r, 200, testNewSite)
			case "new.example.org":
				if r.URL.Path == "/" {
					return testSiteResponse(r, 200, "sample home")
				}
				return testSiteResponse(r, 200, "sample list")
			}
			return nil, errors.New("unexpected")
		}
		items, _, err = s.p.Search(t.Context(), 1, "normal")
		if err != nil || len(items) != 1 || items[0].Title != "normal" || s.p.preferredSite() != testNewSite {
			t.Fatal("after empty search")
		}
	})
	t.Run("post trial prepares next visit", func(t *testing.T) {
		counts := &siteCounters{}
		code := `
exports.siteVerify = function(address, text) { return text === "sample home" }
exports.siteCandidates = function(page, text) { return ["https://new.example.org"] }
function read(term) {
  const base=host.preferredSite()||"https://old.example.org"
  const response=host.fetch({url:base+"/read?q="+term,siteRequest:true})
  if(response.status!==200||response.body!=="sample list") throw Error("failed")
  return {items:[{id:host.dramaId(term),title:term}]}
}
exports.search=function(page,term){
  const base=host.preferredSite()||"https://old.example.org"
  if(host.siteTrial()) host.fetch({url:base+"/read?q=submit",method:"POST",body:"sample",siteRequest:true})
  return read(term)
}
exports.catalogPage=function(page,category){return read(category||"sample")}
`
		s := newTestSiteRuntime(t, testSiteManifest(), code)
		s.set(t, true)
		s.respond = func(r *http.Request) (*http.Response, error) {
			counts.add(r.URL.Hostname() + r.URL.Path + ":" + r.Method)
			switch r.URL.Hostname() {
			case "old.example.org":
				return nil, &net.DNSError{IsNotFound: true}
			case "publish.example.org":
				return testSiteResponse(r, 200, testNewSite)
			case "new.example.org":
				if r.URL.Path == "/" {
					return testSiteResponse(r, 200, "sample home")
				}
				if r.Method != "GET" {
					return testSiteResponse(r, 200, "sample list")
				}
				return testSiteResponse(r, 200, "sample list")
			}
			return nil, errors.New("unexpected")
		}
		if _, _, err := s.p.Search(t.Context(), 1, "post"); err == nil {
			t.Fatal("post original error")
		}
		if counts.get("new.example.org/read:POST") != 0 {
			t.Fatal("post replayed")
		}
		if s.p.preferredSite() != testNewSite || s.policy(t)["activeSite"] != testNewSite {
			t.Fatal("post fallback commit")
		}
		if _, _, err := s.p.Search(t.Context(), 1, "next"); err != nil {
			t.Fatal("after post")
		}
		if counts.get("new.example.org/read:POST") != 0 {
			t.Fatal("normal post")
		}
	})
}

func TestAutoSiteRecoveryGrantFinalURL(t *testing.T) {
	m := testSiteManifest()
	delete(m, "autoSiteRecovery")
	m["hosts"] = []string{"old.example.org"}
	code := `
exports.get=function(){
  const r=host.fetch({url:"https://granted.example.net/start",siteRequest:true,followRedirects:true,anyStatus:true})
  return {url:r.url,status:r.status,body:r.body}
}
exports.text=function(){
  const r=host.fetchText({url:"https://granted.example.net/start",siteRequest:true})
  return {url:r.url,body:r.body}
}
exports.cross=function(){
  host.fetch({url:"https://granted.example.net/cross",siteRequest:true,followRedirects:true,anyStatus:true})
  return {ok:true}
}
`
	s := newTestSiteRuntime(t, m, code)
	s.respond = func(r *http.Request) (*http.Response, error) {
		switch r.URL.Path {
		case "/start":
			resp, _ := testSiteResponse(r, 302, "")
			resp.Header.Set("Location", "https://www.granted.example.net/end")
			return resp, nil
		case "/end":
			return testSiteResponse(r, 200, "sample list")
		case "/cross":
			resp, _ := testSiteResponse(r, 302, "")
			resp.Header.Set("Location", "https://other.example.net/end")
			return resp, nil
		}
		return testSiteResponse(r, 200, "sample list")
	}
	if err := s.p.saveSiteGrant("https://granted.example.net"); err != nil {
		t.Fatal("grant save")
	}
	var getResult struct {
		URL    string `json:"url"`
		Status int    `json:"status"`
		Body   string `json:"body"`
	}
	if err := s.p.call(t.Context(), "get", &getResult); err != nil {
		t.Fatal("grant fetch")
	}
	if getResult.URL != "https://www.granted.example.net/end" || getResult.Status != 200 || getResult.Body != "sample list" {
		t.Fatal("final fetch url")
	}
	var textResult struct {
		URL  string `json:"url"`
		Body string `json:"body"`
	}
	if err := s.p.call(t.Context(), "text", &textResult); err != nil {
		t.Fatal("grant text")
	}
	if textResult.URL != "https://www.granted.example.net/end" || textResult.Body != "sample list" {
		t.Fatal("final text url")
	}
	if err := s.p.call(t.Context(), "cross", &struct {
		OK bool `json:"ok"`
	}{}); err == nil {
		t.Fatal("cross redirect")
	}
}

func TestAutoSiteRecoveryHealthAndCaches(t *testing.T) {
	t.Run("commit clears related health and catalog state", func(t *testing.T) {
		s := newTestSiteRuntime(t, testSiteManifest(), testScript)
		s.set(t, true)
		e := s.nativeEngine
		e.health.items = map[string]moduleHealth{testSiteID: {Source: testSiteID, OK: true}}
		e.catalogs = map[string][]LibraryDrama{testSiteID: {{ID: testSiteID + ":old"}}}
		e.catalogStates = map[string]nativeCatalogState{testSiteID: {Page: 1}}
		e.catalogIndex = map[string]map[string]int{testSiteID: {}}
		e.recommendations = map[string]nativeRecommendationState{}
		e.categoryOptions = map[string][]Category{testSiteID: {{Name: "old"}}}
		e.categoryVersions = map[string]string{testSiteID: "old"}
		e.providerStates = map[string]json.RawMessage{testSiteID: json.RawMessage(`{"old":true}`)}
		if _, _, err := s.p.Search(t.Context(), 1, "clear"); err != nil {
			t.Fatal("recover")
		}
		e.health.mu.Lock()
		_, healthFound := e.health.items[testSiteID]
		e.health.mu.Unlock()
		e.mu.Lock()
		_, catalogFound := e.catalogs[testSiteID]
		_, catalogStateFound := e.catalogStates[testSiteID]
		_, categoryFound := e.categoryOptions[testSiteID]
		_, providerStateFound := e.providerStates[testSiteID]
		e.mu.Unlock()
		if healthFound || catalogFound || catalogStateFound || categoryFound || providerStateFound {
			t.Fatal("related cache cleared")
		}
	})
	t.Run("probe uses restricted channel for active site", func(t *testing.T) {
		s := newTestSiteRuntime(t, testSiteManifest(), testScript)
		s.set(t, true)
		if _, _, err := s.p.Search(t.Context(), 1, "probe"); err != nil {
			t.Fatal("recover")
		}
		var direct atomic.Int32
		s.downloader.client = &http.Client{Transport: testSiteTransport(func(r *http.Request) (*http.Response, error) {
			direct.Add(1)
			return nil, errors.New("direct channel blocked")
		})}
		result, err := s.probeModuleReachability(t.Context(), testSiteID)
		if err != nil || result == nil || !result.OK || direct.Load() != 0 {
			t.Fatal("restricted health probe")
		}
	})
}

func TestAutoSiteRecoveryLegacyFileAndCleanup(t *testing.T) {
	s := newTestSiteRuntime(t, testSiteManifest(), testScript)
	if s.downloader.SaveState(legacySiteKey(testSiteID), []byte(testNewSite)) != nil {
		t.Fatal("legacy setup")
	}
	mod, err := readModule(filepath.Join(s.downloader.moduleRoot(), testSiteID))
	if err != nil {
		t.Fatal("legacy read module")
	}
	p := mod.provider(s.downloader).(*jsProvider)
	if p.preferredSite() != testNewSite || p.currentSite() != testNewSite {
		t.Fatal("legacy pin read")
	}
	if err := p.clearSiteGrant(); err != nil {
		t.Fatal("legacy clear")
	}
	if legacy, err := s.downloader.LoadState(legacySiteKey(testSiteID)); err != nil || len(legacy) != 0 {
		t.Fatal("legacy file cleared")
	}
	if access, err := s.downloader.LoadState(siteAccessKey(testSiteID)); err != nil || len(access) != 0 {
		t.Fatal("new access cleared")
	}
	cleared := mod.provider(s.downloader).(*jsProvider)
	if cleared.preferredSite() != "" || cleared.sitePolicy().Enabled {
		t.Fatal("legacy revoked")
	}
}
