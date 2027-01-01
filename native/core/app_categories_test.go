package core

import (
	"context"
	"fmt"
	"slices"
	"testing"
)

func TestInstalledModuleCategoriesKeepLegacyGroupsAndRefreshOnCodeChange(t *testing.T) {
	const id = "categoryfixture"
	const manifest = `{"id":"categoryfixture","name":"Fixture","version":"1.0.0","runtime":"js","api":1,"adult":false}`
	engine := &nativeEngine{
		directory: t.TempDir(), cacheDirectory: t.TempDir(),
		downloader: &Downloader{cfg: Config{dataDir: t.TempDir()}},
	}
	t.Cleanup(func() { Unregister(id) })
	install := func(script string) {
		t.Helper()
		file := testModulePackage(t, "", map[string]string{moduleManifest: manifest, moduleEntry: script})
		info, err := prepareOne(t, engine, file)
		if err != nil {
			t.Fatal(err)
		}
		if _, err := engine.installModule(info.Token); err != nil {
			t.Fatal(err)
		}
	}
	install(`module.exports = {categories() {
		return [{id: "root", name: "Legacy", group: "Channels", parent: 42}];
	}};`)
	ctx := context.Background()
	legacy, err := engine.nativeCategories(ctx, id, false)
	if err != nil || len(legacy) != 2 || legacy[0].ID != "" || legacy[1] != (Category{ID: "root", Name: "Legacy", Group: "Channels"}) {
		t.Fatalf("legacy categories = %+v, %v", legacy, err)
	}

	install(`module.exports = {categories() {
		const items = [];
		for (let i = 0; i < 2100; i++) {
			items.push({id: "item-" + i, name: "Item " + i, group: "Genres", parent: "root"});
		}
		return {items: items.concat({id: "root", name: "Updated", group: "Channels"})};
	}};`)
	got, err := engine.nativeCategories(ctx, id, false)
	if err != nil || len(got) != 2102 || got[2100].ID != "item-2099" || got[2100].Parent != "root" || got[2101].Name != "Updated" {
		t.Fatalf("updated categories: %d, %v", len(got), err)
	}

	engine.rememberCategories(id, "1.0.0", legacy)
	install(`module.exports = {categories() { return []; }};`)
	got, err = engine.nativeCategories(ctx, id, false)
	if err != nil || len(got) != len(legacy) || got[1] != legacy[1] {
		t.Fatalf("legacy cache fallback = %+v, %v", got, err)
	}
	provider, ok := engine.downloader.provider(id)
	if !ok {
		t.Fatal("installed provider missing")
	}
	engine.rememberCategories(id, fmt.Sprintf("2:%x", provider.(*jsProvider).module.revision), legacy)
	got, err = engine.nativeCategories(ctx, id, false)
	if err != nil || !slices.Equal(got, legacy) {
		t.Fatalf("previous schema cache fallback = %+v, %v", got, err)
	}
}

func TestNestedModuleCategoriesUseExistingCatalogTreeAndPagination(t *testing.T) {
	const source = "nestedcatalog"
	module, err := parseModule([]byte(`{"id":"nestedcatalog","name":"Fixture","runtime":"js","api":2,"adult":false}`), []byte(`
module.exports = {
  categories(force) {
    const items = [
      {id: "movie", name: "电影", group: "点播", children: [
        null, {id: 42, name: "非法类型"},
        {id: "action", name: " 动作 ", parent: "series", numberedPagination: true,
          children: [{id: "deep", name: "三级"}]},
        {id: "classic", name: "重复的扁平分类"},
        {id: "series", name: "重复的父分类"},
        {id: "bad|id", name: "非法标识"},
        {id: " leading", name: "非法空白"},
        {id: "app:recommend", name: "保留标识"},
        {id: "local:recent", name: "保留标识"},
        {id: "blank", name: " "},
      ]},
      {id: "series", name: "剧集", children: [
        {id: "action", name: "重复的子分类"},
        {id: "series_action", name: "动作"},
      ]},
      {id: "classic", name: "经典", parent: "movie", group: "片库"},
      {id: "plain", name: "单级", children: {}},
    ];
    return force ? {items, incomplete: true} : items;
  },
  validCategory(id) { return ["movie", "series", "action", "series_action", "classic", "plain"].includes(id); },
  catalogPage(page, id) {
    const key = (id || "all") + "-" + page;
    return {items: [{id: host.dramaId(key), sourceId: key, title: key}],
      hasMore: page < 6, pagination: {page, totalPages: 6}};
  },
};`))
	if err != nil {
		t.Fatal(err)
	}
	Register(module.descriptor(), module.provider)
	t.Cleanup(func() { Unregister(source) })
	ctx := context.Background()
	engine := newNumberedTestEngine(t)
	want := []Category{
		{Name: "全部"},
		{ID: "movie", Name: "电影", Group: "点播"},
		{ID: "action", Name: "动作", Parent: "movie", NumberedPagination: true},
		{ID: "series", Name: "剧集"},
		{ID: "series_action", Name: "动作", Parent: "series"},
		{ID: "classic", Name: "经典", Parent: "movie", Group: "片库"},
		{ID: "plain", Name: "单级"},
	}
	got, err := engine.nativeCategories(ctx, source, true)
	if err != nil || !slices.Equal(got, want) || len(engine.categoryOptions) != 0 {
		t.Fatalf("partial categories = %+v, %v, cache = %+v", got, err, engine.categoryOptions)
	}
	engine.rememberCategories(source, fmt.Sprintf("2:%x", module.revision), []Category{want[0], want[1]})
	got, err = engine.nativeCategories(ctx, source, false)
	if err != nil || !slices.Equal(got, want) {
		t.Fatalf("categories after upgrading old cache = %+v, %v", got, err)
	}
	reloaded := &nativeEngine{directory: engine.directory, cacheDirectory: engine.cacheDirectory, downloader: engine.downloader}
	reloaded.loadCatalogCache()
	if got := reloaded.categoryOptions[source]; !slices.Equal(got, want) {
		t.Fatalf("categories from disk = %+v", got)
	}
	if ValidNativeSearchCategory(source, "action") {
		t.Fatal("catalog child was accepted as a search category")
	}
	for _, category := range []string{"", "movie", "action"} {
		prefix := category
		if prefix == "" {
			prefix = "all"
		}
		for page := 1; page <= 2; page++ {
			got, err := engine.nativeCatalog(ctx, nativeInput{Source: source, Category: category, Page: page})
			key := fmt.Sprintf("%s-%d", prefix, page)
			if err != nil || len(got.Items) != 1 || got.Items[0].SourceID != key || !got.HasMore {
				t.Fatalf("catalog %q page %d = %+v, %v", category, page, got, err)
			}
			if category == "action" && (got.Pagination == nil || *got.Pagination != (CatalogPagination{Page: page, TotalPages: 6})) {
				t.Fatalf("child catalog page %d pagination = %+v", page, got.Pagination)
			}
		}
	}
	gotPage, err := engine.nativeNumberedCatalog(ctx, nativeInput{Source: source, Category: "action", Page: 5})
	if err != nil || len(gotPage.Items) != 1 || gotPage.Items[0].SourceID != "action-5" ||
		gotPage.Pagination == nil || *gotPage.Pagination != (CatalogPagination{Page: 5, TotalPages: 6}) {
		t.Fatalf("numbered child catalog = %+v, %v", gotPage, err)
	}
}
