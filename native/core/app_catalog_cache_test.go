package core

import (
	"errors"
	"slices"
	"testing"
	"time"
)

func TestTagSearchCacheIncludesOtherCategoriesFromSameSource(t *testing.T) {
	first := LibraryDrama{Source: "hongguo", ID: "hongguo:first"}
	categorized := LibraryDrama{Source: "hongguo", ID: "hongguo:other"}
	foreign := LibraryDrama{Source: "other", ID: "other:item"}
	engine := &nativeEngine{catalogs: map[string][]LibraryDrama{
		"hongguo":              {first},
		"hongguo|comic_series": {first, categorized},
		"hongguo|short_play":   {categorized},
		"other|short_play":     {foreign},
	}}
	all := engine.readCatalogCache("hongguo", true, false).Items
	var ids []string
	for _, item := range all {
		ids = append(ids, item.ID)
	}
	if !slices.Equal(ids, []string{first.ID, categorized.ID}) {
		t.Fatalf("expected unique same-source items, got %v", ids)
	}
	if ordinary := engine.nativeCached("hongguo").Items; len(ordinary) != 1 || ordinary[0].ID != first.ID {
		t.Fatalf("ordinary catalog changed: %+v", ordinary)
	}
}

func TestCatalogSnapshotsStayUnchangedAfterMetadataWrites(t *testing.T) {
	const base, category = "demo", "demo|recent"
	drama := LibraryDrama{ID: "demo:1", Source: base, Title: "原名", Cover: "https://example.invalid/first.jpg"}
	engine := &nativeEngine{
		directory: t.TempDir(), cacheDirectory: t.TempDir(), downloader: &Downloader{},
		catalogs: map[string][]LibraryDrama{}, catalogStates: map[string]nativeCatalogState{},
	}
	result := nativeCatalogResult{Page: 1, Items: []LibraryDrama{drama}}
	if err := engine.saveCatalogCache(category, &result); err != nil {
		t.Fatal(err)
	}
	original := engine.snapshotCatalogDiskLocked()
	detail := drama
	detail.Title = "新名"
	if err := engine.saveDetailMetadata(detail); err != nil {
		t.Fatal(err)
	}
	updated := engine.snapshotCatalogDiskLocked()
	const newCover = "https://example.invalid/second.jpg"
	engine.saveCoverAddress(detail, newCover)
	for _, key := range []string{base, category} {
		old, middle := original.disk.Catalogs[key][0], updated.disk.Catalogs[key][0]
		current, ok := engine.lookupDramaLocked(key, drama.ID)
		if !ok || old.Title != drama.Title || old.Cover != drama.Cover ||
			middle.Title != detail.Title || middle.Cover != drama.Cover ||
			current.Title != detail.Title || current.Cover != newCover {
			t.Fatalf("%s: original=%+v updated=%+v current=%+v", key, old, middle, current)
		}
	}
	if result.Items[0].Title != drama.Title || result.Items[0].Cover != drama.Cover {
		t.Fatalf("original response changed: %+v", result.Items)
	}
}

func TestCatalogFreshOnlyReadKeepsExplicitStaleFallback(t *testing.T) {
	engine := &nativeEngine{
		catalogs:      map[string][]LibraryDrama{"demo": {{ID: "demo:a"}}},
		catalogStates: map[string]nativeCatalogState{},
	}
	for _, state := range []nativeCatalogState{
		{}, {UpdatedAt: time.Now().Add(-nativeCatalogTTL)},
		{UpdatedAt: time.Now().Add(time.Hour)}, {UpdatedAt: time.Now(), Warning: "incomplete"},
	} {
		engine.catalogStates["demo"] = state
		if cached := engine.readCatalogCache("demo", false, true); cached.Fresh || len(cached.Items) != 0 {
			t.Fatalf("fresh-only read used stale cache: %+v", cached)
		}
		if cached := engine.nativeCached("demo"); cached.Fresh || len(cached.Items) != 1 {
			t.Fatalf("explicit stale fallback missing: %+v", cached)
		}
	}
	engine.catalogStates["demo"] = nativeCatalogState{UpdatedAt: time.Now()}
	if cached := engine.readCatalogCache("demo", false, true); !cached.Fresh || len(cached.Items) != 1 {
		t.Fatalf("fresh cache missing: %+v", cached)
	}
	engine.catalogSaveError = errors.New("write failed")
	if engine.readCatalogCache("demo", false, true).Fresh || engine.nativeCached("demo").Warning == "" {
		t.Fatal("save error ignored")
	}
}

func TestCatalogRefreshKeepsLoadedPagesAndStoredMetadata(t *testing.T) {
	const source = "demo"
	previous := []LibraryDrama{
		{ID: "demo:first", Source: source, Title: "第一部"},
		{ID: "demo:second", Source: source, Title: "第二部", Category: "都市", Tags: []string{"成长"}},
		{ID: "demo:third", Source: source, Title: "第三部"},
	}
	engine := &nativeEngine{
		directory: t.TempDir(), cacheDirectory: t.TempDir(), downloader: &Downloader{},
		catalogs: map[string][]LibraryDrama{source: previous},
		catalogStates: map[string]nativeCatalogState{
			source: {Page: 3, HasMore: true},
		},
	}
	result := nativeCatalogResult{
		Page:       1,
		Pagination: &CatalogPagination{Page: 1, TotalPages: 6},
		Items: []LibraryDrama{
			{ID: "demo:second", Source: source, Title: "更新的标题", Category: "短剧"},
			{ID: "demo:new", Source: source, Title: "新上架"},
		},
	}
	if err := engine.saveCatalogCache(source, &result); err != nil {
		t.Fatal(err)
	}
	var ids []string
	for _, item := range result.Items {
		ids = append(ids, item.ID)
	}
	if !slices.Equal(ids, []string{"demo:second", "demo:new", "demo:first", "demo:third"}) ||
		result.Page != 3 || !result.HasMore || result.Items[0].Title != "更新的标题" ||
		result.Items[0].Category != "都市" || !slices.Equal(result.Items[0].Tags, []string{"成长"}) {
		t.Fatalf("unexpected refresh: %+v", result)
	}
	cached := engine.nativeCached(source)
	if !cached.Fresh || cached.Pagination == nil || cached.Pagination.TotalPages != 6 {
		t.Fatalf("pagination missing from cache: %+v", cached)
	}
}
