package core

import (
	"context"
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
}
