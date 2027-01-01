package tvbox

import (
	"context"
	"os"
	"testing"
)

func TestLiveFetchConfiguredSubscription(t *testing.T) {
	if os.Getenv("GUOAPP_TVBOX_LIVE") != "1" {
		t.Skip("设置 GUOAPP_TVBOX_LIVE=1 才会真正下载订阅")
	}
	u := os.Getenv("GUOAPP_TVBOX_URL")
	if u == "" {
		t.Skip("未提供本地 GUOAPP_TVBOX_URL")
	}
	cfg, err := FetchConfig(context.Background(), nil, u)
	if err != nil {
		t.Fatalf("fetch: %T", err)
	}
	sup, skip := 0, 0
	kinds := map[SiteKind]int{}
	for _, s := range cfg.Sites {
		if s.Supported {
			sup++
		} else {
			skip++
		}
		kinds[s.Kind]++
	}
	t.Logf("sites=%d supported=%d skipped=%d kinds=%v", len(cfg.Sites), sup, skip, kinds)
}
