package tvbox

import (
	"encoding/base64"
	"slices"
	"testing"
)

func TestParseConfigWithCommentsAndClassification(t *testing.T) {
	raw := []byte(`
// 饭太硬测试配置
{
  "spider": "https://example.com/fan.jar;md5;1234",
  "sites": [
    {"key": "cms1", "name": "高清影视", "type": 1, "api": "https://cms.example.com/api.php/provide/vod/", "searchable": 1},
    {"key": "t4_1", "name": "玩偶 T4", "type": 4, "api": "https://t4.example.com/vod", "searchable": 1},
    {"key": "jar1", "name": "传统爬虫", "type": 3, "api": "csp_Fan", "searchable": 1}
  ]
}
`)
	cfg, err := ParseConfig(raw)
	if err != nil {
		t.Fatalf("ParseConfig failed: %v", err)
	}
	if len(cfg.Sites) != 3 {
		t.Fatalf("expected 3 sites, got %d", len(cfg.Sites))
	}
	if !cfg.Sites[0].Supported || cfg.Sites[0].Kind != KindCMS {
		t.Fatalf("site 0 expected supported CMS, got %+v", cfg.Sites[0])
	}
	if !cfg.Sites[1].Supported || cfg.Sites[1].Kind != KindT4 {
		t.Fatalf("site 1 expected supported T4, got %+v", cfg.Sites[1])
	}
	if cfg.Sites[2].Supported || cfg.Sites[2].Kind != KindJar {
		t.Fatalf("site 2 expected unsupported Jar, got %+v", cfg.Sites[2])
	}
}

func TestParseBase64ObfuscatedConfig(t *testing.T) {
	inner := `{"sites":[{"key":"k1","name":"测试源","type":4,"api":"https://t4.example.com/api"}]}`
	encoded := "deadbeef**" + base64.StdEncoding.EncodeToString([]byte(inner))
	cfg, err := ParseConfig([]byte(encoded))
	if err != nil {
		t.Fatalf("ParseConfig base64 failed: %v", err)
	}
	if len(cfg.Sites) != 1 || cfg.Sites[0].Key != "k1" || !cfg.Sites[0].Supported {
		t.Fatalf("unexpected sites: %+v", cfg.Sites)
	}
}

func TestParseAPISiteConfig(t *testing.T) {
	cfg, err := ParseConfig([]byte(`{
		"sites":[{"key":"original","name":"既有站","type":1,"api":"https://EXAMPLE.com/vod/"}],
		"api_site":[
			{"name":"重复","api":"https://example.com/vod"},
			{"name":"AV-采集","api":"https://cms.example.com/api/Vod","detail":"https://cms.example.com/","paichu":"3, 7，3"},
			{"name":"重复改名","api":"https://CMS.EXAMPLE.COM/api/Vod/"},
			{"name":"不同路径","api":"https://cms.example.com/api/vod","paichu":[8,"9"]},
			{"name":"无效","api":"https://"},
			{"name":"无效字段","api":123}
		]
	}`))
	if err != nil {
		t.Fatal(err)
	}
	if len(cfg.Sites) != 3 || cfg.Sites[0].Key != "original" {
		t.Fatalf("sites = %+v", cfg.Sites)
	}
	first, second := cfg.Sites[1], cfg.Sites[2]
	if !first.Supported || first.Kind != KindCMS || !first.Adult ||
		first.DetailURL != "https://cms.example.com/" || !slices.Equal(first.ExcludedCategories, []string{"3", "7"}) {
		t.Fatalf("first = %+v", first)
	}
	if second.Adult || second.Key == first.Key || !slices.Equal(second.ExcludedCategories, []string{"8", "9"}) {
		t.Fatalf("second = %+v", second)
	}
	renamed, err := ParseConfig([]byte(`{"api_site":[{"name":"新名称","api":"https://cms.example.com/api/Vod"}]}`))
	if err != nil || len(renamed.Sites) != 1 || renamed.Sites[0].Key != first.Key {
		t.Fatalf("renamed = %+v, err = %v", renamed, err)
	}
}

func TestMirrorCandidates(t *testing.T) {
	raw := "https://raw.githubusercontent.com/a/b/main/tvbox.json"
	got := MirrorCandidates(raw)
	if len(got) != 4 || got[0] != raw {
		t.Fatalf("github 地址应给出直连 + 3 个镜像，实际 %v", got)
	}
	if plain := MirrorCandidates("https://example.com/a.json"); len(plain) != 1 {
		t.Fatalf("非 github 地址不应加镜像，实际 %v", plain)
	}
	mirrored := "https://ghfast.top/https://raw.githubusercontent.com/a/b/main/x.json"
	if list := MirrorCandidates(mirrored); len(list) != 1 {
		t.Fatalf("已镜像地址不应再次叠加，实际 %v", list)
	}
}
