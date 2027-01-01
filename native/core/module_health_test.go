package core

import (
	"context"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"
)

func TestModuleHealthProbeUsesDeclaredPathAndPrioritizesCatalog(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/catalog" && r.Header.Get("Referer") != "" {
			w.WriteHeader(http.StatusNoContent)
			return
		}
		w.WriteHeader(http.StatusForbidden)
	}))
	defer server.Close()

	engine := &nativeEngine{directory: t.TempDir(), downloader: &Downloader{client: server.Client()}}
	legacy := SourceDescriptor{ID: "test-health-legacy", BaseURL: server.URL}
	explicit := SourceDescriptor{ID: "test-health-explicit", BaseURL: server.URL, HealthProbePath: "/catalog"}
	for _, descriptor := range []SourceDescriptor{legacy, explicit} {
		Register(descriptor, func(Host) Provider { return &registryTestProvider{descriptor: descriptor} })
		t.Cleanup(func() { Unregister(descriptor.ID) })
	}

	root, err := engine.probeModuleReachability(context.Background(), legacy.ID)
	if err != nil || root == nil || root.OK || !root.Inconclusive || root.Failures != 0 {
		t.Fatalf("old module root = %+v, %v", root, err)
	}
	declared, err := engine.probeModuleReachability(context.Background(), explicit.ID)
	if err != nil || declared == nil || !declared.OK || declared.StatusCode != http.StatusNoContent {
		t.Fatalf("declared path = %+v, %v", declared, err)
	}

	engine.recordCatalogSuccess(legacy.ID, time.Now().Add(-3*time.Second))
	state, err := engine.probeModuleReachability(context.Background(), legacy.ID)
	if err != nil || state == nil || !state.OK || state.Basis != "catalog" || state.StatusCode != 0 {
		t.Fatalf("observed catalog = %+v, %v", state, err)
	}
	order := engine.health.order([]SourceDescriptor{explicit, legacy}, []string{legacy.ID, explicit.ID})
	if order[0].ID != legacy.ID {
		t.Fatalf("catalog should rank ahead of a generic HTTP probe: %+v", order)
	}
}

func TestLegacyHTTPFailureRemainsNeutral(t *testing.T) {
	now := time.Now()
	item := moduleHealth{CheckedAt: now, StatusCode: 404, Failures: 3}
	neutral := item.effective(now)
	if !neutral.Inconclusive || neutral.Failures != 0 {
		t.Fatalf("legacy failure = %+v", neutral)
	}
}

type playbackProbeTestProvider struct {
	registryTestProvider
	resolve func(Task) ProviderMedia
}

func (p *playbackProbeTestProvider) CatalogPage(context.Context, int, string) ([]Drama, bool, error) {
	return []Drama{
		{ID: ProviderDramaID(p.descriptor.ID, "first")},
		{ID: ProviderDramaID(p.descriptor.ID, "second")},
	}, false, nil
}

func (p *playbackProbeTestProvider) Detail(context.Context, string) (Drama, []Chapter, error) {
	return Drama{}, []Chapter{
		{VIP: true},
		{VideoURL: "https://site.invalid/watch"},
	}, nil
}

func (p *playbackProbeTestProvider) ResolveMedia(_ context.Context, task Task) (ProviderMedia, error) {
	return p.resolve(task), nil
}

func TestModulePlaybackProbePersistsFailureAndCanRetry(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusNoContent)
	}))
	defer server.Close()
	descriptor := SourceDescriptor{ID: "test-health-playback", BaseURL: server.URL, HealthProbePath: "/status"}
	provider := &playbackProbeTestProvider{registryTestProvider: registryTestProvider{descriptor: descriptor}}
	Register(descriptor, func(Host) Provider { return provider })
	t.Cleanup(func() { Unregister(descriptor.ID) })
	engine := &nativeEngine{directory: t.TempDir(), downloader: &Downloader{client: server.Client()}}
	ctx := context.Background()
	provider.resolve = func(task Task) ProviderMedia {
		if task.Index != 2 || task.Chapter.VIP {
			t.Fatalf("expected free episode, got %+v", task)
		}
		return ProviderMedia{}
	}

	failed, err := engine.probeModule(ctx, descriptor.ID)
	if err != nil || failed == nil || failed.Basis != "playback" || failed.OK || failed.Inconclusive || failed.Error == "" {
		t.Fatalf("empty playback result = %+v, %v", failed, err)
	}
	if reachability, err := engine.probeModuleReachability(ctx, descriptor.ID); err != nil || !reachability.OK {
		t.Fatalf("site should still respond: %+v, %v", reachability, err)
	}
	engine.recordCatalogSuccess(descriptor.ID, time.Now())
	var reloaded moduleHealthStore
	states := reloaded.snapshot(engine.directory, []string{descriptor.ID})
	if len(states) != 1 || states[0].OK || states[0].Basis != "playback" {
		t.Fatalf("site and catalog success should not mask playback failure: %+v", states)
	}

	provider.resolve = func(task Task) ProviderMedia {
		if task.DramaID == ProviderDramaID(descriptor.ID, "second") {
			return ProviderMedia{Variants: []ProviderMedia{{URL: "https://media.invalid/stream"}}}
		}
		return ProviderMedia{URL: "not-a-url"}
	}
	retried, err := engine.probeModule(ctx, descriptor.ID)
	if err != nil || retried == nil || !retried.OK || retried.Basis != "playback" || retried.Error != "" {
		t.Fatalf("valid playback variant on second sample = %+v, %v", retried, err)
	}
}
