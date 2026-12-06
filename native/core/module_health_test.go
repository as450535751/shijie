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

	root, err := engine.probeModule(context.Background(), legacy.ID, true)
	if err != nil || root == nil || root.OK || !root.Inconclusive || root.Failures != 0 {
		t.Fatalf("old module root = %+v, %v", root, err)
	}
	declared, err := engine.probeModule(context.Background(), explicit.ID, true)
	if err != nil || declared == nil || !declared.OK || declared.StatusCode != http.StatusNoContent {
		t.Fatalf("declared path = %+v, %v", declared, err)
	}

	engine.recordCatalogSuccess(legacy.ID, time.Now().Add(-3*time.Second))
	state, err := engine.probeModule(context.Background(), legacy.ID, true)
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
