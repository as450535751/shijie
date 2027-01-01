package core

import (
	"bytes"
	"context"
	"crypto/tls"
	"errors"
	"io"
	"net"
	"net/http"
	"net/url"
	"strings"
	"testing"
	"time"

	"duanjuapp/native/core/internal/mirror"
	"duanjuapp/native/core/tvbox"
)

const mirrorTestFile = "https://raw.githubusercontent.com/demo/sample/stable/sub/data.json"

func mirrorTestEngine(transport roundTripFunc) *nativeEngine {
	return &nativeEngine{downloader: &Downloader{client: &http.Client{Transport: transport}}}
}

func mirrorResponse(status int, body []byte) *http.Response {
	return &http.Response{StatusCode: status, Body: io.NopCloser(bytes.NewReader(body))}
}

func TestSubscriptionMirrorScope(t *testing.T) {
	u, err := url.Parse(mirrorTestFile)
	if err != nil {
		t.Fatal("test address")
	}
	withUser := *u
	withUser.User = url.User("demo")
	for _, address := range []string{
		withUser.String(), mirrorTestFile + "?demo=1", mirrorTestFile + "#part",
		"https://example.invalid/github.com/demo/sample/main/data.json",
		"https://raw.githubusercontent.com.invalid/demo/sample/main/data.json",
		"https://raw.githubusercontent.com:8443/demo/sample/main/data.json",
		"https://raw.githubusercontent.com/demo/sample/main/../data.json",
		"https://raw.githubusercontent.com/demo/sample/main/%2e%2e/data.json",
		"https://example.invalid/" + mirrorTestFile,
		strings.Replace(mirrorTestFile, "https:", "http:", 1),
	} {
		for _, candidates := range [][]string{expandIndexAddresses(address), tvbox.MirrorCandidates(address)} {
			if len(candidates) != 1 || candidates[0] != address {
				t.Fatal("private, nested or ambiguous link must remain direct")
			}
		}
	}
	for _, address := range []string{mirrorTestFile, "https://github.com/demo/sample/raw/stable/sub/data.json"} {
		index := expandIndexAddresses(address)
		if len(index) < 2 || index[0] != address || !strings.HasSuffix(index[1], "/demo/sample@stable/sub/data.json") {
			t.Fatal("preserve index project, revision and path")
		}
		sub := tvbox.MirrorCandidates(address)
		if len(sub) < 2 || sub[0] != address || !strings.HasSuffix(sub[1], address) {
			t.Fatal("preserve subscription address")
		}
	}
}

func TestRepositoryMirrorSwitch(t *testing.T) {
	valid := moduleIndexJSON(t, map[string]any{"format": moduleIndexFormat, "modules": []moduleIndexEntry{}})
	candidates := expandIndexAddresses(mirrorTestFile)
	calls := 0
	engine := mirrorTestEngine(func(req *http.Request) (*http.Response, error) {
		if calls >= len(candidates) || req.URL.String() != candidates[calls] {
			t.Fatal("mirror order")
		}
		if deadline, ok := req.Context().Deadline(); !ok || time.Until(deadline) > mirror.AttemptTimeout {
			t.Fatal("bounded mirror attempt")
		}
		calls++
		switch calls {
		case 1:
			return nil, context.DeadlineExceeded
		case 2:
			return mirrorResponse(502, nil), nil
		case 3:
			return mirrorResponse(200, nil), nil
		default:
			return mirrorResponse(200, valid), nil
		}
	})
	result, err := engine.repositoryIndex(context.Background(), mirrorTestFile)
	if err != nil || calls != 4 || result["mirrorNotice"] != "已自动切换到可用镜像，模块仓库加载成功" || result["warning"] != nil {
		t.Fatal("successful switch notice")
	}
}

func TestMirrorAttemptLeavesTimeForFallback(t *testing.T) {
	ctx, stop := context.WithTimeout(context.Background(), 10*time.Second)
	defer stop()
	parent, _ := ctx.Deadline()
	attempt, cancel := mirror.Attempt(ctx, 0, 4)
	defer cancel()
	deadline, ok := attempt.Deadline()
	if !ok || parent.Sub(deadline) < 7*time.Second {
		t.Fatal("reserve time for remaining addresses")
	}
	single, release := mirror.Attempt(ctx, 0, 1)
	defer release()
	if deadline, _ := single.Deadline(); !deadline.Equal(parent) {
		t.Fatal("single address keeps its original budget")
	}
}

func TestRepositoryBranchFallbackIsNotMirrorSwitch(t *testing.T) {
	valid := moduleIndexJSON(t, map[string]any{"format": moduleIndexFormat, "modules": []moduleIndexEntry{}})
	calls := 0
	engine := mirrorTestEngine(func(req *http.Request) (*http.Response, error) {
		calls++
		if calls == 1 {
			return mirrorResponse(404, nil), nil
		}
		if !strings.HasSuffix(req.URL.Path, "/master/index.json") {
			t.Fatal("try the other branch on the same host")
		}
		return mirrorResponse(200, valid), nil
	})
	result, err := engine.repositoryIndex(context.Background(), "demo/sample")
	if err != nil || calls != 2 || result["mirrorNotice"] != nil {
		t.Fatal("no mirror notice for branch change")
	}
	engine = mirrorTestEngine(func(req *http.Request) (*http.Response, error) {
		return mirrorResponse(404, nil), nil
	})
	_, err = engine.repositoryIndex(context.Background(), "demo/sample")
	if err == nil || !strings.Contains(err.Error(), "已尝试 2 个地址") {
		t.Fatal("count actual branch attempts only")
	}
}

func TestSubscriptionMirrorStopsOnTerminalFailure(t *testing.T) {
	for _, status := range []int{200, 401, 403, 404, 429, 503} {
		calls := 0
		engine := mirrorTestEngine(func(req *http.Request) (*http.Response, error) {
			calls++
			response := mirrorResponse(status, nil)
			if status == 503 {
				response.Header = http.Header{"Retry-After": {"30"}}
			}
			return response, nil
		})
		ctx := context.Background()
		if result, err := engine.repositoryIndex(ctx, mirrorTestFile); err == nil || result != nil || calls != 1 {
			t.Fatal("terminal index failure")
		}
		if cfg, err := tvbox.FetchConfig(ctx, engine.downloader.client, mirrorTestFile); err == nil || cfg != nil || calls != 2 {
			t.Fatal("terminal subscription failure")
		}
	}
	if mirror.Retryable(&tls.CertificateVerificationError{}) || mirror.Retryable(context.Canceled) {
		t.Fatal("certificate errors and cancellations must stop retries")
	}
	if !mirror.Retryable(&net.OpError{Op: "read", Net: "tcp", Err: net.ErrClosed}) {
		t.Fatal("connection closed while reading")
	}
}

func TestSubscriptionMirrorExhaustionAndCancellation(t *testing.T) {
	calls := 0
	engine := mirrorTestEngine(func(req *http.Request) (*http.Response, error) {
		calls++
		return nil, &net.DNSError{IsTimeout: true, Name: req.URL.Host}
	})
	ctx := context.Background()
	result, err := engine.repositoryIndex(ctx, mirrorTestFile)
	if err == nil || result != nil || calls != len(expandIndexAddresses(mirrorTestFile)) ||
		strings.Contains(err.Error(), "https:") || !strings.Contains(err.Error(), "请求超时") {
		t.Fatal("bounded index failures without request URLs")
	}
	calls = 0
	cfg, err := tvbox.FetchConfig(ctx, engine.downloader.client, mirrorTestFile)
	if err == nil || cfg != nil || calls != 4 || err.Error() != "已尝试原地址和 3 个镜像：请求超时" {
		t.Fatal("subscription exhaustion includes actual attempts")
	}
	for _, subscription := range []bool{false, true} {
		ctx, cancel := context.WithCancel(context.Background())
		calls = 0
		engine = mirrorTestEngine(func(req *http.Request) (*http.Response, error) {
			calls++
			cancel()
			return nil, io.EOF
		})
		if subscription {
			_, err = tvbox.FetchConfig(ctx, engine.downloader.client, mirrorTestFile)
		} else {
			_, err = engine.repositoryIndex(ctx, mirrorTestFile)
		}
		cancel()
		if calls != 1 || !errors.Is(err, context.Canceled) {
			t.Fatal("parent cancellation must stop new requests")
		}
	}
}

func TestTVBoxMirrorNoticeOnlyOnSuccessfulSwitch(t *testing.T) {
	tvboxMu.Lock()
	original, loaded := tvboxSubs, tvboxLoaded
	tvboxSubs, tvboxLoaded = nil, true
	tvboxMu.Unlock()
	t.Cleanup(func() {
		tvboxMu.Lock()
		defer tvboxMu.Unlock()
		for _, sub := range tvboxSubs {
			for _, id := range sub.RegisteredIDs {
				Unregister(id)
			}
		}
		tvboxSubs, tvboxLoaded = original, loaded
	})
	valid := moduleIndexJSON(t, map[string]any{
		"sites":      []tvbox.Site{{Key: "demo", Name: "Demo", API: "https://example.invalid/demo"}},
		"UsedMirror": true,
	})
	calls := 0
	engine := mirrorTestEngine(func(req *http.Request) (*http.Response, error) {
		calls++
		switch calls {
		case 1:
			return nil, &net.DNSError{IsNotFound: true}
		case 2:
			return mirrorResponse(404, nil), nil
		case 3:
			return mirrorResponse(200, moduleIndexJSON(t, map[string]any{})), nil
		}
		return mirrorResponse(200, valid), nil
	})
	ctx := context.Background()
	result, err := engine.tvboxSubscribe(ctx, mirrorTestFile, "demo")
	if err != nil || calls != 4 || result["mirrorNotice"] != "已自动切换到可用镜像，订阅成功" || result["url"] != mirrorTestFile {
		t.Fatal("subscription keeps its original address and reports mirror use")
	}
	if engine.tvboxStatus()["mirrorNotice"] != nil {
		t.Fatal("mirror notice must not persist")
	}
	result, err = engine.tvboxSubscribe(ctx, mirrorTestFile, "demo")
	if err != nil || calls != 5 || result["mirrorNotice"] != nil || result["count"] != 1 {
		t.Fatal("direct refresh must not duplicate subscriptions or report a switch")
	}
}
