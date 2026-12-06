package core

import (
	"context"
	"encoding/json"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// realZipCategoryHost 按模块清单允许的主机回放一份离线 HTML。
type realZipCategoryHost struct {
	Host
	html  string
	paths []string
}

func (host *realZipCategoryHost) LoadState(string) ([]byte, error) { return nil, nil }
func (host *realZipCategoryHost) Fetch(_ context.Context, req HTTPRequest) (HTTPResponse, error) {
	address, err := url.Parse(req.URL)
	if err != nil {
		return HTTPResponse{}, err
	}
	host.paths = append(host.paths, address.RequestURI())
	return HTTPResponse{Status: 200, Body: []byte(host.html)}, nil
}

func realZipNativeCall(t *testing.T, action, source, category string, output any) string {
	t.Helper()
	body, err := json.Marshal(nativeInput{Action: action, Source: source, Category: category})
	if err != nil {
		t.Fatal(err)
	}
	var envelope struct {
		OK    bool
		Error string
		Data  json.RawMessage
	}
	if err := json.Unmarshal([]byte(NativeRequest(string(body))), &envelope); err != nil {
		t.Fatal(err)
	}
	if envelope.OK && output != nil {
		if err := json.Unmarshal(envelope.Data, output); err != nil {
			t.Fatal(err)
		}
	}
	return envelope.Error
}

func loadZipModule(t *testing.T, root, source string) (*jsModule, error) {
	t.Helper()
	return readModule(filepath.Join(root, source))
}

func TestOriginalZipCategoryHost(t *testing.T) {
	root := os.Getenv("SHIJIE_CATEGORY_FIXTURE")
	if root == "" {
		t.Skip("SHIJIE_CATEGORY_FIXTURE 未设置")
	}
	type fixture struct {
		source  string
		realKey string
		html    string
		invalid string
	}
	for _, fixture := range []fixture{
		{source: "miju", realKey: "Hsck:22", html: `<div class="mj-card" href="/?m=list&u=Hsck&k=22&p=1"><div class="mj-card-title">Fixture</div></div>`, invalid: "sh:missing"},
		{source: "x404", realKey: "heiliao/38", html: `<div class="cell_box"><a title="Fixture" href="/detail/zy/123.html"></a></div>`, invalid: "heiliao/999"},
		{source: "tangxin", realKey: "a:冰凡接1/1原味", html: `<a class="video-card" href="/videos/abc/"><h3 class="title">Fixture</h3></a>`, invalid: "不存在"},
		{source: "yk8", realKey: "913", html: `<div class="list"><a title="Fixture" href="/video/info/123.html"></a></div>`, invalid: "9999999"},
	} {
		t.Run(fixture.source+"/"+fixture.realKey, func(t *testing.T) {
			module, err := loadZipModule(t, root, fixture.source)
			if err != nil {
				t.Fatal(err)
			}
			host := &realZipCategoryHost{html: fixture.html}
			Register(module.descriptor(), func(Host) Provider { return module.provider(host) })
			t.Cleanup(func() { Unregister(fixture.source) })
			engine := &nativeEngine{directory: t.TempDir(), cacheDirectory: t.TempDir(), downloader: &Downloader{}}
			nativeState.Lock()
			previous := nativeState.engine
			nativeState.engine = engine
			nativeState.Unlock()
			t.Cleanup(func() { nativeState.Lock(); nativeState.engine = previous; nativeState.Unlock() })
			p, _ := engine.downloader.provider(fixture.source)
			if !p.Descriptor().ValidCategory(fixture.realKey) {
				t.Fatalf("%q not a valid category per module", fixture.realKey)
			}
			var categories struct {
				Items []Category
			}
			if failure := realZipNativeCall(t, "categories", fixture.source, "", &categories); failure != "" {
				t.Fatal(failure)
			}
			// 关键断言：宿主预检必须放行模块已发布分类。
			if failure := realZipNativeCall(t, "cached", fixture.source, fixture.realKey, nil); failure != "" {
				t.Fatalf("cached %q = %q", fixture.realKey, failure)
			}
			// 动态分类不能简单信。这里只证明 catalog 不再在预检处报「内容分类无效」。
			if failure := realZipNativeCall(t, "catalog", fixture.source, fixture.realKey, nil); failure == "内容分类无效" {
				t.Fatalf("catalog %q still rejected at precheck", fixture.realKey)
			}
			for _, invalid := range []string{fixture.invalid, fixture.realKey + "|evil", fixture.realKey + "\x00x", strings.Repeat("中", 43)} {
				for _, action := range []string{"cached", "catalog"} {
					if failure := realZipNativeCall(t, action, fixture.source, invalid, nil); failure != "内容分类无效" {
						t.Errorf("%s invalid %q = %q, want 内容分类无效", action, invalid, failure)
					}
				}
			}
			_, _, catalogErr := p.CatalogPage(context.Background(), 1, fixture.realKey)
			t.Logf("categories=%d valid=%v paths=%v moduleCatalogError=%q", len(categories.Items)-1, true, host.paths, errString(catalogErr))
		})
	}
}

func TestValidNativeCategoryLenientOpaqueIDs(t *testing.T) {
	descriptor := SourceDescriptor{ID: "opaque", ValidCategory: func(string) bool { return true }}
	Register(descriptor, func(Host) Provider { return nil })
	t.Cleanup(func() { Unregister("opaque") })
	for _, category := range []string{"ckbh/21", "a:冰凡接1/1原味", `path\like`, "Hsck:22"} {
		if !ValidNativeCategory("opaque", category) {
			t.Errorf("ValidNativeCategory(%q) = false", category)
		}
	}
	for _, category := range []string{"", "unknown", "ck|x", "ck\x00x", "ck\r\nx", strings.Repeat("x", 129)} {
		want := category == "" || len(category) <= 128 && !strings.ContainsAny(category, "|\x00\r\n")
		if got := ValidNativeCategory("opaque", category); got != want {
			t.Errorf("ValidNativeCategory(%q) = %v, want %v", category, got, want)
		}
	}
}

func errString(err error) string {
	if err == nil {
		return ""
	}
	return err.Error()
}
