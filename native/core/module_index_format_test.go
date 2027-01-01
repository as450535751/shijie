package core

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"strings"
	"testing"
)

const invalidIndexHint = "模块仓库索引格式无效，请检查订阅地址"

func moduleIndexJSON(t *testing.T, value any) []byte {
	t.Helper()
	raw, err := json.Marshal(value)
	if err != nil {
		t.Fatal("encode index test data")
	}
	return raw
}

func TestParseModuleIndexInvalidFormat(t *testing.T) {
	check := func(t *testing.T, raw []byte) {
		t.Helper()
		entries, err := parseModuleIndex(raw)
		if entries != nil || err == nil || err.Error() != invalidIndexHint {
			t.Fatal("invalid index hint")
		}
	}
	t.Run("truncated JSON", func(t *testing.T) {
		raw := moduleIndexJSON(t, map[string]any{"format": moduleIndexFormat})
		check(t, raw[:len(raw)-1])
	})
	empty := []moduleIndexEntry{}
	for name, value := range map[string]any{
		"null":            nil,
		"array":           empty,
		"missing format":  map[string]any{"modules": empty},
		"null format":     map[string]any{"format": nil, "modules": empty},
		"old format":      map[string]any{"format": moduleIndexFormat - 1, "modules": empty},
		"negative format": map[string]any{"format": -1, "modules": empty},
		"format type":     map[string]any{"format": "1", "modules": empty},
		"missing modules": map[string]any{"format": moduleIndexFormat},
		"null modules":    map[string]any{"format": moduleIndexFormat, "modules": nil},
		"modules type":    map[string]any{"format": moduleIndexFormat, "modules": map[string]any{}},
		"entry type":      map[string]any{"format": moduleIndexFormat, "modules": []bool{true}},
		"future missing":  map[string]any{"format": moduleIndexFormat + 1},
		"future invalid":  map[string]any{"format": moduleIndexFormat + 1, "modules": false},
	} {
		t.Run(name, func(t *testing.T) {
			check(t, moduleIndexJSON(t, value))
		})
	}
}

func TestParseModuleIndexEmptyAndFuture(t *testing.T) {
	index := map[string]any{"format": moduleIndexFormat, "modules": []moduleIndexEntry{}}
	entries, err := parseModuleIndex(moduleIndexJSON(t, index))
	if err != nil || entries == nil || len(entries) != 0 {
		t.Fatal("valid empty index")
	}
	future := moduleIndexFormat + 1
	index["format"] = future
	entries, err = parseModuleIndex(moduleIndexJSON(t, index))
	if entries != nil || err == nil || err.Error() != fmt.Sprintf("索引格式为第 %d 版，请更新应用", future) {
		t.Fatal("future index upgrade hint")
	}
}

func indexTestEntry(id string) moduleIndexEntry {
	hash := strings.Repeat("a", 64)
	return moduleIndexEntry{
		ID: id, Name: id, Version: "1.0.0", API: moduleAPIVersion,
		Repo: "demo/example", Tag: "v1.0.0",
		SHA256: map[string]string{moduleManifest: hash, moduleEntry: hash},
	}
}

func TestParseModuleIndexEntries(t *testing.T) {
	first, second := indexTestEntry("first"), indexTestEntry("second")
	newer, olderAPI := first, second
	newer.Version = "1.1.0"
	olderAPI.API, olderAPI.Version = moduleMinAPIVersion, "2.0.0"
	raw := moduleIndexJSON(t, map[string]any{
		"format":  moduleIndexFormat,
		"modules": []moduleIndexEntry{{}, first, second, newer, olderAPI},
	})
	entries, err := parseModuleIndex(raw)
	if err != nil || len(entries) != 2 {
		t.Fatal("filter unusable and duplicate entries")
	}
	if entries[0].ID != first.ID || entries[0].Version != newer.Version ||
		entries[1].ID != second.ID || entries[1].API != second.API {
		t.Fatal("retain order and prefer higher API then newer version")
	}
}

func TestModuleIndexFormatFallback(t *testing.T) {
	const base = "https://example.invalid/"
	bad, unavailable, good := base+"bad.json", base+"offline.json", base+"good.json"
	original := moduleIndexAddresses
	t.Cleanup(func() { moduleIndexAddresses = original })
	moduleIndexAddresses = []string{bad, unavailable, good}
	valid := moduleIndexJSON(t, map[string]any{
		"format": moduleIndexFormat, "modules": []moduleIndexEntry{indexTestEntry("demo")},
	})
	invalid := moduleIndexJSON(t, map[string]any{"format": moduleIndexFormat})
	client := &http.Client{Transport: roundTripFunc(func(req *http.Request) (*http.Response, error) {
		status, body := http.StatusOK, invalid
		switch req.URL.String() {
		case good:
			body = valid
		case unavailable:
			status = http.StatusBadGateway
		}
		return &http.Response{StatusCode: status, Body: io.NopCloser(bytes.NewReader(body))}, nil
	})}
	engine := &nativeEngine{downloader: &Downloader{client: client}}
	ctx := context.Background()
	entries, mirror, err := engine.moduleIndex(ctx)
	if err != nil || mirror != 2 || len(entries) != 1 || entries[0].ID != "demo" {
		t.Fatal("fall back to the next usable mirror")
	}
	store, err := engine.mergedModuleStore(ctx, bad)
	items, ok := store["items"].([]moduleIndexEntry)
	if err != nil || !ok || len(items) == 0 || items[len(items)-1].ID != "demo" {
		t.Fatal("retain official entries on custom index failure")
	}
	warning := "自定义仓库读取失败，已回退官方索引：读取模块索引失败：" + invalidIndexHint
	if store["warning"] != warning {
		t.Fatal("custom index fallback warning")
	}
	moduleIndexAddresses = []string{unavailable, bad, unavailable}
	store, err = engine.mergedModuleStore(ctx, good)
	items, ok = store["items"].([]moduleIndexEntry)
	if err != nil || !ok || len(items) == 0 || items[len(items)-1].ID != "demo" {
		t.Fatal("retain custom entries on official index failure")
	}
	warning = "官方索引读取失败，仅显示自定义仓库：读取模块索引失败（3 个镜像均不可用）：HTTP 502；" + invalidIndexHint + " 等 3 条"
	if store["warning"] != warning {
		t.Fatal("mixed failures retain their order, reasons and total")
	}
}

func TestModuleIndexWithoutDefaultRepository(t *testing.T) {
	original := moduleIndexAddresses
	t.Cleanup(func() { moduleIndexAddresses = original })
	moduleIndexAddresses = nil
	engine := &nativeEngine{}
	ctx := context.Background()
	if _, _, err := engine.moduleIndex(ctx); err == nil || err.Error() != "未配置模块仓库，请先添加仓库地址" {
		t.Fatal("no configured repository")
	}
	store, err := engine.moduleStore(ctx)
	items, ok := store["items"].([]moduleIndexEntry)
	if err != nil || !ok || len(items) != len(bundledIndexEntries()) || store["warning"] != nil {
		t.Fatal("use only bundled entries without a default repository")
	}
}
