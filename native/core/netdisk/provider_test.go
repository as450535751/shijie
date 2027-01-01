package netdisk

import (
	"context"
	"encoding/json"
	"errors"
	"os"
	"testing"
)

func TestShareProviderDetection(t *testing.T) {
	for _, tc := range []struct {
		host, provider string
	}{
		{"pan.quark.cn", "quark"},
		{"Drive.UC.cn", "uc"},
		{"alipan.com", "alipan"},
		{"www.alipan.com", "alipan"},
		{"aliyundrive.com", "alipan"},
		{"www.aliyundrive.com", "alipan"},
	} {
		raw := "HTTPS://" + tc.host + "/s/demo-1_A"
		text := "分享：push://" + raw + "。"
		if ExtractShareURL(text) != raw || DetectProvider(text) != tc.provider {
			t.Error("share domain or identifier")
		}
		client, err := ProviderFor(text, nil)
		if tc.provider == "alipan" {
			if !errors.Is(err, ErrUnsupportedProvider) || client != nil {
				t.Error("unsupported provider")
			}
			continue
		}
		if err != nil || client.ID() != tc.provider || !client.Match(text) {
			t.Error("provider selection")
		}
	}
	for _, raw := range []string{
		"", "unrelated", "https://pan.quark.cn/s/", "https://drive.uc.cn/file/demo",
		"https://notpan.quark.cn/s/demo", "https://drive.uc.cn.invalid/s/demo",
		"https://invalid.example@pan.quark.cn/s/demo", "ftp://drive.uc.cn/s/demo",
		"https://invalid.example/?next=https://pan.quark.cn/s/demo",
	} {
		client, err := ProviderFor(raw, nil)
		if !errors.Is(err, ErrBadShare) || client != nil || ExtractShareURL(raw) != "" || DetectProvider(raw) != "" {
			t.Error("invalid share accepted")
		}
	}
}

func TestSharePasscodeRoundTrip(t *testing.T) {
	base := "https://drive.uc.cn/s/demo-1_A"
	for _, tc := range []struct {
		raw, wantURL, code string
	}{
		{base, base, ""},
		{"push://" + base + "?pwd=F1k2", base + "?pwd=F1k2", "F1k2"},
		{base + "?z=2&passcode=Ab12&a=1", base + "?z=2&passcode=Ab12&a=1", "Ab12"},
		{base + "?pwd=F1k2 提取码：Ab12", base + "?pwd=F1k2", "F1k2"},
		{"链接：" + base + "，提取码：Ab12", base + "?pwd=Ab12", "Ab12"},
		{"提取码: Ab12\n" + base + "?z=2", base + "?z=2&pwd=Ab12", "Ab12"},
		{base + "提取码：Ab12", base + "?pwd=Ab12", "Ab12"},
		{base + "/?pwd=Ab12", base + "?pwd=Ab12", "Ab12"},
		{base + "?pwd=Ab123", base + "?pwd=Ab123", ""},
		{base + "?pwd=&pwd=Ab12", base + "?pwd=&pwd=Ab12", "Ab12"},
		{base + "?pwd=Ab12#view", base + "?pwd=Ab12#view", "Ab12"},
		{base + "?z=2#view 提取码：Ab12", base + "?z=2&pwd=Ab12#view", "Ab12"},
		{base + "#view", base, ""},
		{"drive.uc.cn/s/demo-1_A", "drive.uc.cn/s/demo-1_A", ""},
		{"https://example.invalid/notice " + base, base, ""},
		{base + " https://pan.quark.cn/s/other 提取码：Ab12", base, ""},
	} {
		extracted := ExtractShareURL(tc.raw)
		if extracted != tc.wantURL {
			t.Error("normalized share URL")
		}
		for _, value := range []string{tc.raw, extracted} {
			id, code, err := ParseShareURL(value)
			if err != nil || id != "demo-1_A" || code != tc.code || DetectProvider(value) != "uc" {
				t.Error("share round trip")
			}
		}
	}
}

func TestProviderRejectsWrongAccount(t *testing.T) {
	creds := &Credentials{Provider: "quark", Cookies: []Cookie{{Name: "__puus", Value: "demo"}}}
	if ProviderReady(&Credentials{Provider: "alipan", Cookies: creds.Cookies}) {
		t.Fatal("unsupported login state")
	}
	store := NewStore(t.TempDir())
	data, err := json.Marshal(map[string]*Credentials{"uc": creds})
	if err != nil || os.WriteFile(store.path, data, 0o600) != nil {
		t.Fatal("test store setup")
	}
	if got, err := store.Get("uc"); !errors.Is(err, ErrNotLoggedIn) || got != nil || store.Status()["uc"] {
		t.Fatal("mislabeled stored credentials")
	}
	quark := NewQuark(creds)
	uc := NewUC(creds)
	ucURL := "https://drive.uc.cn/s/demo"
	unreadable := &Store{path: t.TempDir()}
	if client, err := ProviderFor(ucURL, unreadable); err == nil || client != nil {
		t.Fatal("storage failure ignored")
	}
	if quark.Match(ucURL) || uc.Match("https://pan.quark.cn/s/demo") || uc.ready() {
		t.Fatal("provider isolation")
	}
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	if _, err := quark.Share(ctx, ucURL); !errors.Is(err, ErrBadShare) {
		t.Error("wrong provider listing")
	}
	if _, err := quark.ResolveShare(ctx, ucURL, 0); !errors.Is(err, ErrBadShare) {
		t.Error("wrong provider playback")
	}
	if _, err := uc.ResolveShare(ctx, ucURL, 0); !errors.Is(err, ErrNotLoggedIn) {
		t.Error("foreign credentials accepted for playback")
	}
	if _, err := uc.Save(ctx, "demo", "demo", Episode{}); !errors.Is(err, ErrNotLoggedIn) {
		t.Error("foreign credentials accepted for save")
	}
	if _, err := uc.PlayURL(ctx, "demo"); !errors.Is(err, ErrNotLoggedIn) {
		t.Error("foreign credentials accepted for media")
	}
}
