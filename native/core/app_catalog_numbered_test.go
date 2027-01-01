package core

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"reflect"
	"testing"

	"duanjuapp/native/core/tvbox"
)

func newNumberedTestEngine(t *testing.T) *nativeEngine {
	t.Helper()
	return &nativeEngine{
		directory: t.TempDir(), cacheDirectory: t.TempDir(),
		downloader:    &Downloader{cfg: Config{dataDir: t.TempDir()}},
		catalogs:      make(map[string][]LibraryDrama),
		catalogStates: make(map[string]nativeCatalogState),
	}
}

func TestNumberedModuleCatalogUsesIsolatedPages(t *testing.T) {
	const source = "numberedfixture"
	module, err := parseModule([]byte(`{"id":"numberedfixture","name":"Fixture","runtime":"js","api":1,"adult":false}`), []byte(`
module.exports = {
  categories() { return [
    {id: 'movies', name: 'Movies', numberedPagination: true},
    {id: 'open', name: 'Open', numberedPagination: true},
    {id: 'cursor', name: 'Cursor'},
  ]; },
  validCategory() { return true; },
  catalogPage(page, category) {
    const calls = Number(host.cacheGet('calls') || 0) + 1;
    host.cacheSet('calls', String(calls), 60000);
    const id = category + '-' + page;
    const result = {items: [{id: host.dramaId(id), source: host.source, sourceId: id, title: 'call-' + calls}], hasMore: true};
    if (category !== 'open') result.pagination = {page: page === 8 ? 1 : page, totalPages: 9};
    return result;
  },
};`))
	if err != nil {
		t.Fatal(err)
	}
	Register(module.descriptor(), module.provider)
	t.Cleanup(func() { Unregister(source) })
	ctx := context.Background()
	engine := newNumberedTestEngine(t)
	categories, err := engine.nativeCategories(ctx, source, false)
	if err != nil || len(categories) != 4 || !categories[1].NumberedPagination || categories[3].NumberedPagination {
		t.Fatalf("categories = %+v, %v", categories, err)
	}
	input := nativeInput{Source: source, Category: "movies", Page: 1}
	first, err := engine.nativeCatalog(ctx, input)
	if err != nil || first.Pagination == nil || *first.Pagination != (CatalogPagination{Page: 1, TotalPages: 9}) {
		t.Fatalf("ordinary first page = %+v, %v", first, err)
	}
	input.Page = 2
	second, err := engine.nativeCatalog(ctx, input)
	if err != nil || second.Pagination == nil || second.Pagination.Page != 2 || second.Items[0].SourceID != "movies-2" {
		t.Fatalf("ordinary next page = %+v, %v", second, err)
	}
	file := filepath.Join(engine.cacheDirectory, "catalogs.json")
	before, err := os.ReadFile(file)
	if err != nil {
		t.Fatal(err)
	}

	input.Page = 7
	nativeState.Lock()
	previous := nativeState.engine
	nativeState.engine = engine
	nativeState.Unlock()
	t.Cleanup(func() {
		nativeState.Lock()
		nativeState.engine = previous
		nativeState.Unlock()
	})
	var envelope struct {
		OK   bool                `json:"ok"`
		Data nativeCatalogResult `json:"data"`
	}
	body := NativeRequest(`{"action":"catalogNumberedPage","source":"numberedfixture","category":"movies","page":7,"session":"numbered-fixture","sequence":1}`)
	if err = json.Unmarshal([]byte(body), &envelope); err != nil || !envelope.OK || envelope.Data.Pagination == nil ||
		*envelope.Data.Pagination != (CatalogPagination{Page: 7, TotalPages: 9}) || len(envelope.Data.Items) != 1 || envelope.Data.Items[0].SourceID != "movies-7" {
		t.Fatalf("numbered FFI result = %s, %v", body, err)
	}
	cached, err := engine.nativeNumberedCatalog(ctx, input)
	if err != nil || !reflect.DeepEqual(cached, envelope.Data) {
		t.Fatalf("numbered cache = %+v, %v", cached, err)
	}
	input.Force = true
	refreshed, err := engine.nativeNumberedCatalog(ctx, input)
	if err != nil || refreshed.Items[0].Title == cached.Items[0].Title {
		t.Fatalf("force reused numbered page: %+v, %v", refreshed, err)
	}
	input.Force, input.Page = false, 8
	if _, err = engine.nativeNumberedCatalog(ctx, input); err == nil {
		t.Fatal("incorrect source page was accepted")
	}
	input.Category, input.Page = "open", 15
	unknown, err := engine.nativeNumberedCatalog(ctx, input)
	if err != nil || unknown.Pagination == nil || *unknown.Pagination != (CatalogPagination{Page: 15}) || !unknown.HasMore {
		t.Fatalf("unknown page count result = %+v, %v", unknown, err)
	}
	input.Category = "cursor"
	if _, err = engine.nativeNumberedCatalog(ctx, input); !errors.Is(err, errNativeNumberedCatalog) {
		t.Fatalf("cursor jump error = %v", err)
	}

	cached = engine.nativeCached(nativeCatalogKey(source, "movies"))
	if len(cached.Items) != 2 || cached.Items[0].SourceID != "movies-1" || cached.Items[1].SourceID != "movies-2" || cached.Page != 2 ||
		cached.Pagination == nil || cached.Pagination.Page != 1 {
		t.Fatalf("accumulated catalog = %+v", cached)
	}
	after, err := os.ReadFile(file)
	if err != nil || !bytes.Equal(before, after) {
		t.Fatalf("numbered reads changed accumulated disk cache: %v", err)
	}
}

func TestNumberedTVBoxCatalogRequiresObservedCategoryPageCount(t *testing.T) {
	const source = "tvbox_numbered_fixture"
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		q := r.URL.Query()
		result := map[string]any{"page": q.Get("pg"), "list": []map[string]string{{"vod_id": q.Get("t") + q.Get("pg"), "vod_name": "Fixture"}}}
		if q.Get("t") != "cursor" {
			result["pagecount"] = "6"
		}
		_ = json.NewEncoder(w).Encode(result)
	}))
	defer server.Close()
	Register(SourceDescriptor{ID: source, Name: source, ValidCategory: func(string) bool { return true }}, func(Host) Provider {
		return &tvboxProvider{id: source, site: tvbox.Site{Key: source, API: server.URL, Kind: tvbox.KindCMS}}
	})
	t.Cleanup(func() { Unregister(source) })
	ctx := context.Background()
	engine := newNumberedTestEngine(t)
	input := nativeInput{Source: source, Category: "movies", Page: 5}
	if _, err := engine.nativeNumberedCatalog(ctx, input); !errors.Is(err, errNativeNumberedCatalog) {
		t.Fatalf("untested category error = %v", err)
	}
	input.Page = 1
	first, err := engine.nativeCatalog(ctx, input)
	if err != nil || first.Pagination == nil || first.Pagination.TotalPages != 6 {
		t.Fatalf("TVBox first page = %+v, %v", first, err)
	}
	input.Page = 5
	jump, err := engine.nativeNumberedCatalog(ctx, input)
	if err != nil || jump.Pagination == nil || *jump.Pagination != (CatalogPagination{Page: 5, TotalPages: 6}) ||
		len(jump.Items) != 1 || jump.Items[0].SourceID != "movies5" {
		t.Fatalf("TVBox jump = %+v, %v", jump, err)
	}
	input.Category, input.Page = "cursor", 1
	legacy, err := engine.nativeCatalog(ctx, input)
	if err != nil || legacy.Pagination != nil {
		t.Fatalf("TVBox cursor = %+v, %v", legacy, err)
	}
	if _, err = engine.nativeNumberedCatalog(ctx, input); !errors.Is(err, errNativeNumberedCatalog) {
		t.Fatalf("TVBox cursor jump error = %v", err)
	}
}

type numberedBundledHost struct {
	moduleTestHost
	page, category string
}

func (h *numberedBundledHost) FetchText(_ context.Context, request TextRequest) (TextResponse, error) {
	address, err := url.Parse(request.URL)
	if err != nil {
		return TextResponse{}, err
	}
	q := address.Query()
	if q.Get("ac") == "list" {
		return TextResponse{Body: `{"code":1,"class":[{"type_id":1,"type_name":"Movies"},{"type_id":6,"type_pid":1,"type_name":"Action"}]}`}, nil
	}
	h.page, h.category = q.Get("pg"), q.Get("t")
	return TextResponse{Body: `{"code":1,"page":4,"pagecount":8,"list":[{"vod_id":9,"vod_name":"Fixture"}]}`}, nil
}

func TestNumberedAuditedBundledModuleLeafCategory(t *testing.T) {
	modules, _ := readBundledModules()
	data, ok := modules["guangsuzy"]
	if !ok {
		t.Skip("Guangsuzy is not embedded in this build")
	}
	module, err := parseModule(data.raw, data.code)
	if err != nil {
		t.Fatal(err)
	}
	host := &numberedBundledHost{}
	provider := module.provider(host).(*jsProvider)
	if !provider.bundledNumberedCategories() {
		t.Skip("Guangsuzy differs from the audited embedded version")
	}
	ctx := context.Background()
	categories, err := provider.Categories(ctx, false)
	if err != nil || len(categories) != 2 || categories[0].NumberedPagination || !categories[1].NumberedPagination {
		t.Fatalf("bundled categories = %+v, %v", categories, err)
	}
	items, more, err := provider.CatalogPage(ctx, 4, "6")
	if err != nil || !more || len(items) != 1 || host.page != "4" || host.category != "6" {
		t.Fatalf("bundled direct page: page=%q category=%q items=%+v, %v", host.page, host.category, items, err)
	}
}
