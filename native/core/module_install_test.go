package core

import (
	"archive/zip"
	"bytes"
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func prepareOne(t *testing.T, engine *nativeEngine, file string) (nativeModuleInfo, error) {
	t.Helper()
	result, err := engine.prepareModule(context.Background(), file, "", "", false)
	if err != nil {
		return nativeModuleInfo{}, err
	}
	return firstModule(result), nil
}

func firstModule(result map[string]any) nativeModuleInfo {
	return result["modules"].([]nativeModuleInfo)[0]
}

func testModulePackage(t *testing.T, folder string, files map[string]string) string {
	t.Helper()
	var buffer bytes.Buffer
	archive := zip.NewWriter(&buffer)
	for name, content := range files {
		writer, err := archive.Create(folder + name)
		if err != nil {
			t.Fatal(err)
		}
		if _, err := writer.Write([]byte(content)); err != nil {
			t.Fatal(err)
		}
	}
	if err := archive.Close(); err != nil {
		t.Fatal(err)
	}
	file := filepath.Join(t.TempDir(), "module.zip")
	if err := os.WriteFile(file, buffer.Bytes(), 0o600); err != nil {
		t.Fatal(err)
	}
	return file
}

func TestModuleInstallPreparesLocalDirectory(t *testing.T) {
	engine := &nativeEngine{downloader: &Downloader{cfg: Config{dataDir: t.TempDir()}}, cacheDirectory: t.TempDir()}
	example := filepath.Join("..", "module_example", "jsexample")
	info, err := prepareOne(t, engine, example)
	if err != nil || info.ID != "jsexample" || info.Token == "" {
		t.Fatalf("directory prepare = %+v, %v", info, err)
	}
	if _, err := prepareOne(t, engine, t.TempDir()); err == nil || !strings.Contains(err.Error(), moduleManifest) {
		t.Fatalf("directory missing manifest error = %v", err)
	}
}

func TestModuleInstallPreservesTokensAcrossSeparatePackages(t *testing.T) {
	example := filepath.Join("..", "module_example", "jsexample")
	manifest, err := os.ReadFile(filepath.Join(example, moduleManifest))
	if err != nil {
		t.Fatal(err)
	}
	code, err := os.ReadFile(filepath.Join(example, moduleEntry))
	if err != nil {
		t.Fatal(err)
	}
	engine := &nativeEngine{downloader: &Downloader{cfg: Config{dataDir: t.TempDir()}}, cacheDirectory: t.TempDir()}
	var prepared []nativeModuleInfo
	for _, id := range []string{"batch-one", "batch-two", "batch-three"} {
		file := testModulePackage(t, "", map[string]string{
			moduleManifest: strings.ReplaceAll(string(manifest), `"jsexample"`, `"`+id+`"`),
			moduleEntry:    string(code),
		})
		info, err := prepareOne(t, engine, file)
		if err != nil || info.ID != id || info.Token == "" {
			t.Fatalf("prepare %s = %+v, %v", id, info, err)
		}
		prepared = append(prepared, info)
		t.Cleanup(func() {
			if _, err := engine.uninstallModule(id); err != nil {
				t.Error(err)
			}
		})
	}
	for _, info := range prepared {
		if _, err := engine.installModule(info.Token); err != nil {
			t.Fatalf("install %s: %v", info.ID, err)
		}
	}
	items, err := engine.modules()
	if err != nil || len(items) != len(prepared) {
		t.Fatalf("modules = %+v, %v", items, err)
	}
	for _, item := range items {
		if item.Error != "" {
			t.Fatalf("module %s: %s", item.ID, item.Error)
		}
	}
}

func TestModuleInstallUpdateAndUninstall(t *testing.T) {
	example := filepath.Join("..", "module_example", "jsexample")
	manifest, err := os.ReadFile(filepath.Join(example, moduleManifest))
	if err != nil {
		t.Fatal(err)
	}
	code, err := os.ReadFile(filepath.Join(example, moduleEntry))
	if err != nil {
		t.Fatal(err)
	}
	engine := &nativeEngine{downloader: &Downloader{cfg: Config{dataDir: t.TempDir()}}, cacheDirectory: t.TempDir()}
	t.Cleanup(func() {
		if _, err := engine.uninstallModule("jsexample"); err != nil {
			t.Fatal(err)
		}
	})

	if _, err := prepareOne(t, engine, testModulePackage(t, "", map[string]string{moduleManifest: string(manifest)})); err == nil || !strings.Contains(err.Error(), moduleEntry) {
		t.Fatalf("package without entry error = %v", err)
	}
	if _, err := prepareOne(t, engine, testModulePackage(t, "a/b/", map[string]string{moduleManifest: string(manifest), moduleEntry: string(code)})); err == nil {
		t.Fatal("deeply nested package was accepted")
	}

	first, err := prepareOne(t, engine, testModulePackage(t, "jsexample/", map[string]string{moduleManifest: string(manifest), moduleEntry: string(code), "README.md": "x"}))
	if err != nil || first.ID != "jsexample" || first.Installed || first.Token == "" {
		t.Fatalf("prepare = %+v, %v", first, err)
	}
	if registeredProviderSource("jsexample") {
		t.Fatal("prepare registered the module")
	}
	result, err := engine.installModule(first.Token)
	if err != nil || result["source"] != "jsexample" || !nativeSourceAvailable("jsexample") {
		t.Fatalf("install = %v, %v", result, err)
	}
	if _, err := os.Stat(filepath.Join(engine.downloader.moduleRoot(), "jsexample", "README.md")); !os.IsNotExist(err) {
		t.Fatalf("extra file was extracted: %v", err)
	}
	if _, err := engine.installModule(first.Token); err == nil {
		t.Fatal("token was reusable")
	}
	before, _ := engine.downloader.provider("jsexample")

	updated := strings.Replace(string(manifest), `"id"`, `"aliases": ["jsexample-old"], "id"`, 1)
	second, err := prepareOne(t, engine, testModulePackage(t, "", map[string]string{moduleManifest: updated, moduleEntry: string(code)}))
	if err != nil || !second.Installed {
		t.Fatalf("update prepare = %+v, %v", second, err)
	}
	if _, err := engine.installModule(second.Token); err != nil {
		t.Fatal(err)
	}
	if after, _ := engine.downloader.provider("jsexample"); after == before || canonicalProviderSource("jsexample-old") != "jsexample" {
		t.Fatal("update did not replace the provider")
	}

	clash := strings.Replace(string(manifest), `"id": "jsexample"`, `"id": "other", "aliases": ["jsexample-old"]`, 1)
	if clash == string(manifest) {
		t.Fatal("example manifest format changed")
	}
	if _, err := prepareOne(t, engine, testModulePackage(t, "", map[string]string{moduleManifest: clash, moduleEntry: string(code)})); err == nil || !strings.Contains(err.Error(), "重复") {
		t.Fatalf("alias conflict error = %v", err)
	}

	items, err := engine.modules()
	if err != nil || len(items) != 1 || items[0].ID != "jsexample" || items[0].Error != "" {
		t.Fatalf("modules = %+v, %v", items, err)
	}
	if _, err := engine.uninstallModule("../jsexample"); err == nil {
		t.Fatal("path traversal was accepted")
	}
	if _, err := engine.uninstallModule("jsexample"); err != nil || nativeSourceAvailable("jsexample") {
		t.Fatalf("uninstall left the module registered: %v", err)
	}
}

func TestUninstallModuleForgetsCategoryCache(t *testing.T) {
	example := filepath.Join("..", "module_example", "jsexample")
	manifest, err := os.ReadFile(filepath.Join(example, moduleManifest))
	if err != nil {
		t.Fatal(err)
	}
	code, err := os.ReadFile(filepath.Join(example, moduleEntry))
	if err != nil {
		t.Fatal(err)
	}
	engine := &nativeEngine{downloader: &Downloader{cfg: Config{dataDir: t.TempDir()}}, cacheDirectory: t.TempDir(), directory: t.TempDir()}
	file := testModulePackage(t, "jsexample/", map[string]string{moduleManifest: string(manifest), moduleEntry: string(code)})
	info, err := prepareOne(t, engine, file)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := engine.installModule(info.Token); err != nil {
		t.Fatal(err)
	}
	engine.mu.Lock()
	engine.categoryOptions = map[string][]Category{"jsexample": {{Name: "全部"}, {ID: "old", Name: "旧分类"}}}
	engine.categoryVersions = map[string]string{"jsexample": "2:old"}
	engine.catalogs = map[string][]LibraryDrama{"jsexample": {}, "jsexample|old": {}}
	engine.catalogStates = map[string]nativeCatalogState{"jsexample": {}, "jsexample|old": {}}
	engine.recommendations = map[string]nativeRecommendationState{"jsexample": {}}
	engine.providerStates = map[string]json.RawMessage{"jsexample": json.RawMessage(`{"page":1}`)}
	if err := engine.writeCatalogDiskLocked(); err != nil {
		t.Fatal(err)
	}
	engine.mu.Unlock()

	if _, err := engine.uninstallModule("jsexample"); err != nil {
		t.Fatal(err)
	}
	if _, ok := engine.categoryOptions["jsexample"]; ok {
		t.Fatal("category cache retained after uninstall")
	}
	if _, ok := engine.categoryVersions["jsexample"]; ok {
		t.Fatal("category version retained after uninstall")
	}
	for key := range engine.catalogs {
		if key == "jsexample" || strings.HasPrefix(key, "jsexample|") {
			t.Fatalf("catalog cache retained: %s", key)
		}
	}
	body, err := os.ReadFile(filepath.Join(engine.cacheDirectory, "catalogs.json"))
	if err != nil {
		t.Fatal(err)
	}
	var disk nativeCatalogDisk
	if err := json.Unmarshal(body, &disk); err != nil {
		t.Fatal(err)
	}
	if _, ok := disk.Categories["jsexample"]; ok {
		t.Fatal("disk category cache retained after uninstall")
	}
}
