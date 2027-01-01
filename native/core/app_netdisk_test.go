package core

import (
	"bytes"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"strings"
	"testing"
	"testing/synctest"

	"duanjuapp/native/core/netdisk"
)

type netdiskTestSite struct {
	id, name, host, api, product string
}

var netdiskTestSites = []netdiskTestSite{
	{"quark", "夸克", "pan.quark.cn", "drive-pc.quark.cn", "ucpro"},
	{"uc", "UC", "drive.uc.cn", "pc-api.uc.cn", "UCBrowser"},
}

func (s netdiskTestSite) share() string {
	return "https://" + s.host + "/s/demo-1_A"
}

func (s netdiskTestSite) credentials() *netdisk.Credentials {
	return &netdisk.Credentials{
		Provider: s.id,
		Cookies:  []netdisk.Cookie{{Name: "__puus", Value: "demo" + s.id}},
	}
}

type netdiskTestTransport struct {
	t        *testing.T
	site     netdiskTestSite
	loggedIn bool
	denied   bool
	code     string
	requests int
	saves    int
}

func (f *netdiskTestTransport) RoundTrip(req *http.Request) (*http.Response, error) {
	f.t.Helper()
	f.requests++
	if req.URL.Scheme != "https" || req.URL.Host != f.site.api || req.URL.Query().Get("pr") != f.site.product ||
		req.Referer() != "https://"+f.site.host+"/" {
		f.t.Error("incorrect netdisk route")
		return nil, errors.New("unexpected destination")
	}
	wantCookie := ""
	if f.loggedIn {
		wantCookie = f.site.credentials().Header()
	}
	if req.Header.Get("Cookie") != wantCookie {
		f.t.Error("incorrect netdisk credentials")
		return nil, errors.New("unexpected credentials")
	}
	var body struct {
		ShareID  string   `json:"pwd_id"`
		Passcode string   `json:"passcode"`
		FIDs     []string `json:"fid_list"`
		Tokens   []string `json:"fid_token_list"`
		FID      string   `json:"fid"`
	}
	if req.Body != nil {
		defer req.Body.Close()
		if json.NewDecoder(req.Body).Decode(&body) != nil {
			return nil, errors.New("request format")
		}
	}
	data := map[string]any{}
	switch req.URL.Path {
	case "/1/clouddrive/share/sharepage/token":
		if body.ShareID != "demo-1_A" || body.Passcode != f.code {
			f.t.Error("share identifier or passcode")
		}
		if !f.denied {
			data["stoken"] = "sample"
		}
	case "/1/clouddrive/share/sharepage/detail":
		if req.URL.Query().Get("pwd_id") != "demo-1_A" || req.URL.Query().Get("stoken") != "sample" {
			f.t.Error("share detail parameters")
		}
		data["list"] = []map[string]any{
			{"fid": "a", "file_name": "one.mp4", "share_fid_token": "one"},
			{"fid": "b", "file_name": "skip.txt"},
			{"fid": "c", "file_name": "two.mkv", "share_fid_token": "two", "size": 2 << 20},
		}
	case "/1/clouddrive/file/sort":
		data["list"] = []map[string]any{{"fid": "tmp", "file_name": "guoapp_tmp", "dir": true}}
	case "/1/clouddrive/share/sharepage/save":
		f.saves++
		if body.ShareID != "demo-1_A" || len(body.FIDs) != 1 || body.FIDs[0] != "c" ||
			len(body.Tokens) != 1 || body.Tokens[0] != "two" {
			f.t.Error("selected episode")
		}
		data["task_id"] = "task"
	case "/1/clouddrive/task":
		data["save_as"] = map[string]any{"save_as_top_fids": []string{"saved"}}
	case "/1/clouddrive/file/v2/play":
		if body.FID != "saved" {
			f.t.Error("playback file")
		}
		data["video_list"] = []map[string]any{{"video_info": map[string]string{"url": "https://media.invalid/two"}}}
	default:
		f.t.Error("unexpected netdisk operation")
		return nil, errors.New("unexpected operation")
	}
	payload, err := json.Marshal(map[string]any{"status": 200, "data": data})
	if err != nil {
		return nil, errors.New("response format")
	}
	return &http.Response{StatusCode: 200, Body: io.NopCloser(bytes.NewReader(payload))}, nil
}

func newNetdiskTest(t *testing.T) (*nativeEngine, *netdisk.Store, *netdiskTestTransport) {
	t.Helper()
	previousTransport := http.DefaultTransport
	transport := &netdiskTestTransport{t: t}
	http.DefaultTransport = transport
	netdiskMu.Lock()
	previousRuntime := netdiskRT
	netdiskRT = nil
	netdiskMu.Unlock()
	t.Cleanup(func() {
		http.DefaultTransport = previousTransport
		netdiskMu.Lock()
		netdiskRT = previousRuntime
		netdiskMu.Unlock()
	})
	engine := &nativeEngine{directory: t.TempDir(), downloader: &Downloader{}}
	rt, err := engine.netdiskInit()
	if err != nil {
		t.Fatal("netdisk test setup")
	}
	return engine, rt.store, transport
}

func TestNetdiskShareAndDetailRoutes(t *testing.T) {
	engine, store, transport := newNetdiskTest(t)
	for _, site := range netdiskTestSites {
		if store.Put(site.credentials()) != nil {
			t.Fatal("test account setup")
		}
	}
	for _, site := range netdiskTestSites {
		transport.site, transport.loggedIn, transport.code = site, true, "Ab12"
		raw := "链接：push://" + site.share() + " 提取码：Ab12"
		url := site.share() + "?pwd=Ab12"
		list, err := engine.netdiskShare(t.Context(), raw)
		info, ok := list.(*netdisk.ShareInfo)
		if err != nil || !ok || !info.LoggedIn || info.Provider != site.id || len(info.Episodes) != 2 {
			t.Fatal("share list")
		}
		result, err := engine.netdiskOpenShare(t.Context(), raw)
		drama, ok := result["drama"].(LibraryDrama)
		if err != nil || !ok || drama.ID != "netdisk:"+url || drama.SourceID != url ||
			drama.Badge != site.name+"网盘" || drama.Episodes != 2 || result["loggedIn"] != true {
			t.Fatal("open share metadata")
		}
		opened, ok := result["chapters"].([]Chapter)
		reopened, err := engine.nativeDetail(t.Context(), LibraryDrama{ID: drama.ID})
		if !ok || err != nil {
			t.Fatal("reopen saved drama")
		}
		details, ok := reopened.(map[string]any)
		detail, hasDrama := details["drama"].(LibraryDrama)
		chapters, hasChapters := details["chapters"].([]Chapter)
		if !ok || !hasDrama || !hasChapters || detail.ID != drama.ID || detail.SourceID != drama.SourceID ||
			detail.Badge != drama.Badge || detail.Title != drama.Title {
			t.Fatal("provider detail metadata")
		}
		for _, items := range [][]Chapter{opened, chapters} {
			if len(items) != 2 || items[1].ID != drama.ID+"#1" || items[1].VideoURL != "netdisk:1|"+url ||
				items[1].EpisodeString(0) != "2" || items[1].MediaSize != 2<<20 {
				t.Fatal("chapter identity or order")
			}
		}
		index := 0
		expanded, ok := (&tvboxProvider{}).expandNetdiskShare(t.Context(), "box:demo", "route", site.id, url, &index)
		if !ok || index != 2 || len(expanded) != 2 || expanded[1].ID != "box:demo#2" || expanded[1].VideoURL != opened[1].VideoURL {
			t.Fatal("TVBox expansion and indexed reference")
		}
	}
}

func TestNetdiskPlaybackRoutes(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		engine, store, transport := newNetdiskTest(t)
		for _, site := range netdiskTestSites {
			if store.Put(site.credentials()) != nil {
				t.Fatal("test account setup")
			}
		}
		for _, site := range netdiskTestSites {
			transport.site, transport.loggedIn, transport.code = site, true, "Ab12"
			url := site.share() + "?z=2&passcode=Ab12&a=1"
			ref := "netdisk:1|" + url
			referer := "https://" + site.host + "/"
			got, err := engine.netdiskPlay(t.Context(), url, 1)
			play, ok := got.(*netdisk.Playback)
			if err != nil || !ok || play.Headers["Referer"] != referer || play.Headers["Cookie"] != site.credentials().Header() {
				t.Fatal("playback route or credentials")
			}
			task := Task{DramaID: "netdisk:" + url, Chapter: Chapter{VideoURL: ref}}
			mainMedia, mainErr := engine.downloader.resolveProviderMedia(t.Context(), task)
			boxMedia, boxErr := (&tvboxProvider{}).ResolveMedia(t.Context(), task)
			if mainErr != nil || boxErr != nil {
				t.Fatal("main or TVBox resolver")
			}
			for _, media := range []ProviderMedia{mainMedia, boxMedia} {
				if media.URL != play.URL || media.Referer != referer || media.Credentials == nil ||
					media.Credentials.Cookie != site.credentials().Header() || media.Credentials.Referer != referer ||
					media.Credentials.UserAgent == "" || media.Credentials.Origin != "https://media.invalid" {
					t.Fatal("legacy playback reference or media origin")
				}
				req, err := http.NewRequest(http.MethodGet, media.URL, nil)
				if err != nil || media.Credentials.apply(req) != nil || req.Header.Get("Cookie") != site.credentials().Header() {
					t.Fatal("same-origin media credentials")
				}
				req.URL.Host = "other.invalid"
				if media.Credentials.apply(req) != nil || req.Header.Get("Cookie") != "" {
					t.Fatal("cross-origin media credentials")
				}
			}
		}
		if transport.saves != 6 {
			t.Fatal("playback operation count")
		}
	})
}

func TestNetdiskDeniedShare(t *testing.T) {
	engine, store, transport := newNetdiskTest(t)
	transport.denied, transport.loggedIn = true, true
	for _, site := range netdiskTestSites {
		if store.Put(site.credentials()) != nil {
			t.Fatal("test account setup")
		}
	}
	for _, site := range netdiskTestSites {
		transport.site = site
		before := transport.requests
		_, openErr := engine.netdiskOpenShare(t.Context(), site.share())
		_, _, detailErr := (&netdiskProvider{}).Detail(t.Context(), site.share())
		_, mediaErr := resolveNetdiskMedia(t.Context(), "netdisk:1|"+site.share())
		if !errors.Is(openErr, netdisk.ErrBadShare) || !errors.Is(detailErr, netdisk.ErrBadShare) ||
			!errors.Is(mediaErr, netdisk.ErrBadShare) || transport.requests != before+3 || transport.saves != 0 {
			t.Error("share rejection must stop resolution")
		}
	}
}

func TestNetdiskGuestIsolation(t *testing.T) {
	for i, site := range netdiskTestSites {
		t.Run(site.id, func(t *testing.T) {
			engine, store, transport := newNetdiskTest(t)
			transport.site = site
			other := netdiskTestSites[1-i]
			if store.Put(other.credentials()) != nil {
				t.Fatal("other account setup")
			}
			for _, incomplete := range []bool{false, true} {
				if incomplete && store.Put(&netdisk.Credentials{Provider: site.id, Cookies: []netdisk.Cookie{{Name: "sample", Value: "demo"}}}) != nil {
					t.Fatal("incomplete account setup")
				}
				status, err := engine.netdiskStatus()
				ready, ok := status["ready"].(map[string]bool)
				if err != nil || !ok || ready[site.id] || !ready[other.id] {
					t.Fatal("independent login state")
				}
				result, err := engine.netdiskOpenShare(t.Context(), site.share())
				if err != nil || result["loggedIn"] != false {
					t.Fatal("guest share")
				}
				if _, _, err := (&netdiskProvider{}).Detail(t.Context(), site.share()); err != nil {
					t.Fatal("guest detail")
				}
				before := transport.requests
				_, directErr := engine.netdiskPlay(t.Context(), site.share(), 1)
				_, mediaErr := resolveNetdiskMedia(t.Context(), "netdisk:1|"+site.share())
				for _, err := range []error{directErr, mediaErr} {
					if !errors.Is(err, netdisk.ErrNotLoggedIn) || !strings.Contains(err.Error(), site.name) {
						t.Fatal("provider login required")
					}
				}
				if transport.requests != before {
					t.Fatal("guest playback request")
				}
			}
			if store.Put(site.credentials()) != nil {
				t.Fatal("account setup before logout")
			}
			if _, err := engine.netdiskLogout(site.id); err != nil || store.Status()[site.id] || !store.Status()[other.id] {
				t.Fatal("isolated logout")
			}
			before := transport.requests
			if _, err := resolveNetdiskMedia(t.Context(), "netdisk:1|"+site.share()); !errors.Is(err, netdisk.ErrNotLoggedIn) || transport.requests != before {
				t.Fatal("stale login after logout")
			}
		})
	}
}

func TestNetdiskInvalidOrUnsupportedShare(t *testing.T) {
	engine, store, transport := newNetdiskTest(t)
	if store.Put(netdiskTestSites[0].credentials()) != nil {
		t.Fatal("test account setup")
	}
	if _, err := engine.netdiskShare(t.Context(), "  "); err == nil {
		t.Error("empty share accepted")
	}
	for _, tc := range []struct {
		host string
		want error
	}{
		{"www.alipan.com", netdisk.ErrUnsupportedProvider},
		{"www.aliyundrive.com", netdisk.ErrUnsupportedProvider},
		{"pan.quark.cn.invalid", netdisk.ErrBadShare},
	} {
		raw := "https://" + tc.host + "/s/demo"
		_, listErr := engine.netdiskShare(t.Context(), raw)
		_, openErr := engine.netdiskOpenShare(t.Context(), raw)
		_, playErr := engine.netdiskPlay(t.Context(), raw, 0)
		_, _, detailErr := (&netdiskProvider{}).Detail(t.Context(), raw)
		_, mediaErr := resolveNetdiskMedia(t.Context(), "netdisk:0|"+raw)
		for _, err := range []error{listErr, openErr, playErr, detailErr, mediaErr} {
			if !errors.Is(err, tc.want) {
				t.Error("unsupported or invalid share status")
			}
		}
	}
	if transport.requests != 0 {
		t.Fatal("unexpected unsupported share request")
	}
	if _, err := (&nativeEngine{}).netdiskClientFor(netdiskTestSites[0].share()); err == nil {
		t.Error("uninitialized storage accepted")
	}
}

func TestNetdiskLegacyReferences(t *testing.T) {
	engine, store, transport := newNetdiskTest(t)
	site := netdiskTestSites[0]
	transport.site, transport.loggedIn = site, true
	if store.Put(site.credentials()) != nil {
		t.Fatal("test account setup")
	}
	for _, raw := range []string{site.share(), "push://" + site.share(), "netdisk:" + site.share()} {
		if idx, url, ok := decodeNetdiskVideoRef(raw); !ok || idx != 0 || url != site.share() {
			t.Error("plain legacy reference")
		}
	}
	for _, raw := range []string{"netdisk:-1|" + site.share(), "netdisk:bad|" + site.share(), "netdisk:1|", "invalid"} {
		if _, err := resolveNetdiskMedia(t.Context(), raw); err == nil {
			t.Error("invalid index accepted")
		}
	}
	if _, err := engine.netdiskPlay(t.Context(), site.share(), -1); !errors.Is(err, netdisk.ErrInvalidEpisode) || transport.requests != 0 {
		t.Fatal("invalid episode requested")
	}
	if _, err := resolveNetdiskMedia(t.Context(), "netdisk:2|"+site.share()); !errors.Is(err, netdisk.ErrInvalidEpisode) || transport.saves != 0 {
		t.Fatal("missing episode must not play first episode")
	}
}
