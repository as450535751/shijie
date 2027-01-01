package core

import (
	"context"
	"crypto/sha1"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"sync"

	"duanjuapp/native/core/tvbox"
)

// 一条订阅线路。同一个订阅地址下的一批站点共用一个分组，
// 分组名取订阅的显示名，这样多条订阅在站源面板里自然分成多组。
type tvboxSubscriptionState struct {
	URL            string       `json:"url"`
	Name           string       `json:"name,omitempty"`
	Spider         string       `json:"spider,omitempty"`
	Sites          []tvbox.Site `json:"sites"`
	RegisteredIDs  []string     `json:"registeredIds"`
	SupportedCount int          `json:"supportedCount"`
	SkippedCount   int          `json:"skippedCount"`
}

// 磁盘格式：同时兼容旧的单订阅对象和新的多订阅数组。
type tvboxConfigFile struct {
	Subscriptions []*tvboxSubscriptionState `json:"subscriptions"`
}

var (
	tvboxMu          sync.Mutex
	tvboxSubs        []*tvboxSubscriptionState
	tvboxLoaded      bool
	tvboxKeySafe     = regexp.MustCompile(`[^a-zA-Z0-9_-]+`)
	spiderBridgeMu   sync.RWMutex
	spiderBridgePort int
)

func (engine *nativeEngine) setSpiderBridge(port int) map[string]any {
	spiderBridgeMu.Lock()
	if port > 0 {
		spiderBridgePort = port
	}
	spiderBridgeMu.Unlock()
	return map[string]any{"ok": true, "port": port}
}

func (engine *nativeEngine) tvboxConfigPath() string {
	dir := filepath.Clean(engine.directory)
	if dir == "" || dir == "." {
		return ""
	}
	return filepath.Join(dir, "tvbox-config.json")
}

// / 订阅分组键：用订阅序号 + 名称哈希，保证重名也不撞。
func tvboxGroupKey(sub *tvboxSubscriptionState) string {
	sum := sha1.Sum([]byte(sub.URL))
	return "tvbox_" + hex.EncodeToString(sum[:3])
}

func tvboxGroupName(sub *tvboxSubscriptionState) string {
	name := strings.TrimSpace(sub.Name)
	if name == "" {
		name = tvboxDefaultName(sub.URL)
	}
	if len([]rune(name)) > 20 {
		runes := []rune(name)
		return string(runes[:20])
	}
	return name
}

// / 没起名字时用域名做显示名，比「饭太硬订阅」这种统一叫法好区分。
func tvboxDefaultName(rawURL string) string {
	if parsed, err := url.Parse(strings.TrimSpace(rawURL)); err == nil && parsed.Hostname() != "" {
		host := strings.TrimPrefix(parsed.Hostname(), "www.")
		if len(host) > 24 {
			host = host[:24]
		}
		return host
	}
	return "订阅"
}

func (engine *nativeEngine) tvboxEnsureLoaded() {
	tvboxMu.Lock()
	defer tvboxMu.Unlock()
	if tvboxLoaded {
		return
	}
	tvboxLoaded = true

	path := engine.tvboxConfigPath()
	if path == "" {
		return
	}
	raw, err := os.ReadFile(path)
	if err != nil {
		return
	}
	var file tvboxConfigFile
	if err := json.Unmarshal(raw, &file); err != nil || len(file.Subscriptions) == 0 {
		// 旧格式：单个对象
		var legacy tvboxSubscriptionState
		if json.Unmarshal(raw, &legacy) != nil || strings.TrimSpace(legacy.URL) == "" {
			return
		}
		file.Subscriptions = []*tvboxSubscriptionState{&legacy}
	}
	tvboxSubs = nil
	for _, sub := range file.Subscriptions {
		if sub == nil || strings.TrimSpace(sub.URL) == "" {
			continue
		}
		sub.RegisteredIDs = registerTVBoxSitesLocked(sub)
		tvboxSubs = append(tvboxSubs, sub)
	}
}

func makeTVBoxSourceID(sub *tvboxSubscriptionState, site tvbox.Site) string {
	key := strings.TrimSpace(site.Key)
	safe := strings.ToLower(tvboxKeySafe.ReplaceAllString(key, "_"))
	safe = strings.Trim(safe, "_")
	// 饭太硬的 key 大量是中文（点我切源、玩偶…），只留 a-z0-9 会全被清空，
	// 一堆站点挤成同一个 id 后在去重里只剩一个。所以永远追加 key 哈希保证唯一。
	// 多条订阅可能含同名站点，再把订阅键掺进去，避免互相覆盖。
	sum := sha1.Sum([]byte(tvboxGroupKey(sub) + "|" + key))
	suffix := hex.EncodeToString(sum[:4])
	prefix := "tvbox_"
	if group := tvboxGroupKey(sub); group != "" {
		prefix = group + "_"
	}
	if safe == "" || safe == "site" {
		return prefix + suffix
	}
	return prefix + safe + "_" + suffix
}

// / 注册一条订阅下的全部站点。调用方持 tvboxMu。
func registerTVBoxSitesLocked(sub *tvboxSubscriptionState) []string {
	registered := make([]string, 0, len(sub.Sites))
	seen := map[string]bool{}
	group := tvboxGroupKey(sub)
	groupName := tvboxGroupName(sub)
	for _, site := range sub.Sites {
		if !site.Supported {
			continue
		}
		id := makeTVBoxSourceID(sub, site)
		if seen[id] {
			continue
		}
		seen[id] = true
		siteCopy := site
		spiderCopy := strings.TrimSpace(sub.Spider)
		var aliases []string
		if parsed, err := url.Parse(strings.TrimSpace(siteCopy.API)); err == nil && parsed.Hostname() != "" {
			aliases = []string{strings.ToLower(parsed.Hostname())}
		}
		Unregister(id)
		Register(SourceDescriptor{
			ID:                id,
			Name:              siteCopy.Name,
			Description:       "订阅源（" + string(siteCopy.Kind) + "）",
			Adult:             siteCopy.Adult,
			Group:             group,
			GroupName:         groupName,
			Aliases:           aliases,
			BaseURL:           strings.TrimSpace(siteCopy.API),
			AllowEmptyCatalog: len(siteCopy.ExcludedCategories) > 0,
			SkipVIPPrompt:     true,
			NoHostRotation:    true,
		}, func(host Host) Provider {
			return &tvboxProvider{id: id, site: siteCopy, spider: spiderCopy, host: host}
		})
		registered = append(registered, id)
	}
	return registered
}

func (engine *nativeEngine) tvboxSaveLocked() {
	path := engine.tvboxConfigPath()
	if path == "" {
		return
	}
	file := tvboxConfigFile{Subscriptions: tvboxSubs}
	encoded, err := json.MarshalIndent(file, "", "  ")
	if err != nil {
		return
	}
	_ = os.WriteFile(path, encoded, 0o600)
}

func tvboxSubView(sub *tvboxSubscriptionState) map[string]any {
	return map[string]any{
		"url":            sub.URL,
		"name":           tvboxGroupName(sub),
		"group":          tvboxGroupKey(sub),
		"supportedCount": sub.SupportedCount,
		"skippedCount":   sub.SkippedCount,
	}
}

func (engine *nativeEngine) tvboxStatus() map[string]any {
	engine.tvboxEnsureLoaded()
	tvboxMu.Lock()
	defer tvboxMu.Unlock()
	items := make([]map[string]any, 0, len(tvboxSubs))
	supported, skipped := 0, 0
	for _, sub := range tvboxSubs {
		items = append(items, tvboxSubView(sub))
		supported += sub.SupportedCount
		skipped += sub.SkippedCount
	}
	// 兼容旧字段：url 取第一条，前端老代码也能读到东西。
	firstURL := ""
	if len(tvboxSubs) > 0 {
		firstURL = tvboxSubs[0].URL
	}
	return map[string]any{
		"url":            firstURL,
		"subscriptions":  items,
		"count":          len(items),
		"supportedCount": supported,
		"skippedCount":   skipped,
	}
}

// / 新增或更新一条订阅。同名/同地址视为更新。
func (engine *nativeEngine) tvboxSubscribe(ctx context.Context, rawURL, name string) (map[string]any, error) {
	u := strings.TrimSpace(rawURL)
	if u == "" {
		return nil, errors.New("请输入订阅接口地址")
	}
	cfg, err := tvbox.FetchConfig(ctx, engine.downloader.client, u)
	if err != nil {
		return nil, err
	}
	supported, skipped := 0, 0
	for _, s := range cfg.Sites {
		if s.Supported {
			supported++
		} else {
			skipped++
		}
	}
	if supported == 0 {
		return nil, errors.New("这条订阅里没有当前可用的站源（纯 .js / 解析型站点暂不支持）")
	}

	tvboxMu.Lock()
	engine.tvboxEnsureLoadedLocked()
	next := &tvboxSubscriptionState{
		URL:            u,
		Name:           strings.TrimSpace(name),
		Spider:         cfg.Spider,
		Sites:          cfg.Sites,
		SupportedCount: supported,
		SkippedCount:   skipped,
	}
	// 同地址的旧订阅先摘掉，再重新注册
	for index, sub := range tvboxSubs {
		if sub.URL != u {
			continue
		}
		for _, id := range sub.RegisteredIDs {
			Unregister(id)
		}
		tvboxSubs = append(tvboxSubs[:index], tvboxSubs[index+1:]...)
		break
	}
	next.RegisteredIDs = registerTVBoxSitesLocked(next)
	tvboxSubs = append(tvboxSubs, next)
	tvboxLoaded = true
	engine.tvboxSaveLocked()
	tvboxMu.Unlock()
	result := engine.tvboxStatus()
	if cfg.UsedMirror {
		result["mirrorNotice"] = "已自动切换到可用镜像，订阅成功"
	}
	return result, nil
}

// / 删除指定订阅（按地址）；地址为空时清空全部。
func (engine *nativeEngine) tvboxClear(rawURL string) (map[string]any, error) {
	tvboxMu.Lock()
	engine.tvboxEnsureLoadedLocked()
	target := strings.TrimSpace(rawURL)
	if target == "" {
		for _, sub := range tvboxSubs {
			for _, id := range sub.RegisteredIDs {
				Unregister(id)
			}
		}
		tvboxSubs = nil
	} else {
		kept := tvboxSubs[:0]
		for _, sub := range tvboxSubs {
			if sub.URL == target {
				for _, id := range sub.RegisteredIDs {
					Unregister(id)
				}
				continue
			}
			kept = append(kept, sub)
		}
		tvboxSubs = kept
	}
	tvboxLoaded = true
	engine.tvboxSaveLocked()
	tvboxMu.Unlock()
	if path := engine.tvboxConfigPath(); path != "" && len(tvboxSubs) == 0 {
		_ = os.Remove(path)
	}
	return engine.tvboxStatus(), nil
}

// / 加载但不加锁（调用方已持 tvboxMu）。
func (engine *nativeEngine) tvboxEnsureLoadedLocked() {
	if tvboxLoaded {
		return
	}
	tvboxLoaded = true
	path := engine.tvboxConfigPath()
	if path == "" {
		return
	}
	raw, err := os.ReadFile(path)
	if err != nil {
		return
	}
	var file tvboxConfigFile
	if err := json.Unmarshal(raw, &file); err != nil || len(file.Subscriptions) == 0 {
		var legacy tvboxSubscriptionState
		if json.Unmarshal(raw, &legacy) != nil || strings.TrimSpace(legacy.URL) == "" {
			return
		}
		file.Subscriptions = []*tvboxSubscriptionState{&legacy}
	}
	tvboxSubs = nil
	for _, sub := range file.Subscriptions {
		if sub == nil || strings.TrimSpace(sub.URL) == "" {
			continue
		}
		sub.RegisteredIDs = registerTVBoxSitesLocked(sub)
		tvboxSubs = append(tvboxSubs, sub)
	}
}

var _ = fmt.Sprintf
