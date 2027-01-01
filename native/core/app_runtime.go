package core

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

type Config struct {
	dataDir         string
	cacheDir        string
	MaxPagesPerSort int
	PageSize        int
	Retries         int
	InsecureTLS     bool
}

type Downloader struct {
	rankings           rankingCache
	cfg                Config
	client             *http.Client
	reserveMu          sync.Mutex
	reserveNext        uint64
	reservations       map[uint64]reservation
	providerMu         sync.Mutex
	providerHosts      map[string]string
	providersMu        sync.Mutex
	providers          map[string]Provider
	providerRevisions  map[string]uint64
	limiter            *requestLimiter
	proxyRouter        *proxyRouter
	directOnce         sync.Once
	directMu           sync.Mutex
	direct             *http.Client
	siteGrantOnce      sync.Once
	siteGrant          *http.Client
	siteChanged        func(string)
	diagnostics        *diagnosticLog
	disableHLSAdFilter atomic.Bool
	coverLenient       coverLenientState
}

func (d *Downloader) filterHLSAdsEnabled() bool {
	return d == nil || !d.disableHLSAdFilter.Load()
}

func DefaultConfig() Config { return Config{MaxPagesPerSort: 50, PageSize: 30, Retries: 2} }

type LibraryDrama struct {
	MetadataSchema int      `json:"metadataSchema"`
	ID             string   `json:"id"`
	Source         string   `json:"source"`
	SourceID       string   `json:"sourceId"`
	Title          string   `json:"title"`
	Description    string   `json:"description"`
	Cover          string   `json:"cover"`
	Episodes       int      `json:"episodes"`
	Category       string   `json:"category"`
	Subtitle       string   `json:"subtitle,omitempty"`
	VIP            *bool    `json:"vip"`
	Heat           string   `json:"heat,omitempty"`
	Views          string   `json:"views,omitempty"`
	OnlineDate     string   `json:"onlineDate,omitempty"`
	Score          string   `json:"score,omitempty"`
	Tags           []string `json:"tags,omitempty"`
	ReleaseStatus  string   `json:"releaseStatus,omitempty"`
	Badge          string   `json:"badge,omitempty"`
}

type nativeInput struct {
	Message         string                  `json:"message"`
	Reason          string                  `json:"reason"`
	SystemProxy     nativeSystemProxy       `json:"systemProxy"`
	Settings        nativeResourceSettings  `json:"settings"`
	JobIDs          []string                `json:"jobIds"`
	PlaybackSession string                  `json:"playbackSession"`
	ResolveOnly     bool                    `json:"resolveOnly"`
	Background      bool                    `json:"background"`
	Foreground      bool                    `json:"foreground"`
	TargetSeconds   float64                 `json:"targetSeconds"`
	StartMS         int64                   `json:"startMs"`
	DurationMS      int64                   `json:"durationMs"`
	Board           string                  `json:"board"`
	Entries         []nativeDownloadEpisode `json:"entries"`
	DownloadOrigin  string                  `json:"downloadOrigin"`
	CacheOwner      string                  `json:"cacheOwner"`
	cachedMedia     *ProviderMedia
	cacheIdentity   string
	attachCache     func(bool)
	attachHLS       func()
	completion      func()
	AutoWifiOnly    bool     `json:"autoWifiOnly"`
	AutoWindow      string   `json:"autoWindow"`
	OnWifi          bool     `json:"onWifi"`
	Charging        bool     `json:"charging"`
	JobID           string   `json:"jobId"`
	Command         string   `json:"command"`
	Action          string   `json:"action"`
	Directory       string   `json:"directory"`
	Cache           string   `json:"cache"`
	VideoCacheBytes *int64   `json:"videoCacheBytes"`
	Downloads       string   `json:"downloads"`
	Source          string   `json:"source"`
	Mirror          *string  `json:"mirror"`
	Page            int      `json:"page"`
	Query           string   `json:"query"`
	Category        string   `json:"category"`
	AllCategories   bool     `json:"allCategories"`
	Cursor          string   `json:"cursor"`
	Room            string   `json:"room"`
	PageSize        int      `json:"pageSize"`
	LiveQuality     string   `json:"liveQuality"`
	AllowedSources  []string `json:"allowedSources"`

	Extend    map[string]string `json:"extend"`
	Drama     LibraryDrama      `json:"drama"`
	Chapter   Chapter           `json:"chapter"`
	Index     int               `json:"index"`
	Quality   int               `json:"quality"`
	Session   string            `json:"session"`
	Sequence  int64             `json:"sequence"`
	Force     bool              `json:"force"`
	Thumbnail bool              `json:"thumbnail"`
	Bundled   bool              `json:"bundled"`
	Since     string            `json:"since"`
	Account   json.RawMessage   `json:"account"`
	Device    string            `json:"device"`
	File      string            `json:"file"`
	URL       string            `json:"url"`
	Referer   string            `json:"referer"`
	Title     string            `json:"title"`
	FileName  string            `json:"fileName"`
	Kind      string            `json:"kind"`
	Token     string            `json:"token"`
	Code      string            `json:"code"`
	Manifest  string            `json:"manifest"`
}

type nativeCatalogResult struct {
	Items       []LibraryDrama     `json:"items"`
	HasMore     bool               `json:"hasMore"`
	Page        int                `json:"page"`
	Warning     string             `json:"warning,omitempty"`
	LocalSearch bool               `json:"localSearch"`
	Fresh       bool               `json:"fresh"`
	Pagination  *CatalogPagination `json:"pagination,omitempty"`
	saveError   error
}

type nativePlan struct {
	ExpiresAt         int64             `json:"expiresAt,omitempty"`
	PrefetchedBytes   int64             `json:"prefetchedBytes,omitempty"`
	PrefetchedSeconds float64           `json:"prefetchedSeconds,omitempty"`
	DanmakuID         string            `json:"danmakuId,omitempty"`
	DanmakuLocal      bool              `json:"danmakuLocal,omitempty"`
	Local             bool              `json:"local"`
	URL               string            `json:"url"`
	DecryptedURL      string            `json:"decryptedUrl,omitempty"`
	Headers           map[string]string `json:"headers"`
	Key               string            `json:"decryptionKey,omitempty"`
	Quality           int               `json:"quality"`
	Qualities         []int             `json:"qualities"`
	Session           string            `json:"session,omitempty"`
	RouteIndex        int               `json:"routeIndex"`
	RouteCount        int               `json:"routeCount"`
}

type nativeSearchEntry struct {
	title string
	desc  string
	tags  []string
	text  string
}

type nativeEngine struct {
	// mirrorURL 是自定义模块仓库的索引地址，空表示用内置索引。
	mirrorMu              sync.Mutex
	mirrorURL             string
	settingsMu            sync.Mutex
	settings              nativeResourceSettings
	dnsStateMu            sync.Mutex
	readMu                sync.Mutex
	reads                 map[string]*nativeReadRequest
	readCount             int
	readQueue             []*nativeReadRequest
	work                  map[string]bool
	downloads             *nativeDownloads
	downloader            *Downloader
	health                moduleHealthStore
	directory             string
	cacheDirectory        string
	videoDisk             *nativeVideoDiskCache
	defaultDownloads      string
	mu                    sync.Mutex
	catalogs              map[string][]LibraryDrama
	catalogIndex          map[string]map[string]int
	searchCacheMu         sync.RWMutex
	searchCache           map[string]nativeSearchEntry
	catalogStates         map[string]nativeCatalogState
	numberedCatalogs      map[nativeNumberedCatalogKey]nativeNumberedCatalogEntry
	categoryOptions       map[string][]Category
	categoryVersions      map[string]string
	providerStates        map[string]json.RawMessage
	providerStatesSaved   []byte
	recommendations       map[string]nativeRecommendationState
	catalogSaveError      error
	catalogSaveErrVersion uint64
	catalogDiskVersion    uint64
	catalogWrittenVersion uint64
	catalogWriteMu        sync.Mutex
	covers                *nativeCoverCache
	stream                *nativeStreamServer
	cast                  nativeCast
	playbacks             map[string]nativePlaybackChoice
	playbackRanges        sync.Map
	playbackRangeHolds    sync.Map
	playbackCacheMu       sync.Mutex
	playbackMu            sync.Mutex
	playbackSequence      int64
	playbackCancel        context.CancelFunc
	sourceCatalogMu       sync.Mutex
	sourceCatalogs        map[string]chan struct{}
}

var nativeState struct {
	sync.Mutex
	engine *nativeEngine
}

func NativeText(value any) string {
	switch v := value.(type) {
	case string:
		return strings.TrimSpace(v)
	case map[string]any:
		for _, key := range []string{"url", "src", "cover", "image", "pic"} {
			if text := NativeText(v[key]); text != "" {
				return text
			}
		}
	case []any:
		for _, entry := range v {
			if text := NativeText(entry); text != "" {
				return text
			}
		}
	case json.Number:
		return string(v)
	case float64:
		return strconv.Itoa(int(v))
	case int:
		return strconv.Itoa(v)
	}
	return ""
}

func NativeNormalize(drama Drama) LibraryDrama {
	cover := ""
	for _, value := range []any{drama.Cover, drama.CoverURL, drama.CoverURLSnake, drama.Image, drama.ImageURL, drama.ImageURLSnake, drama.Img, drama.Pic, drama.Picture, drama.Poster, drama.Thumb, drama.Thumbnail} {
		if candidate := NormalizeNativeCoverAddress(NativeText(value)); candidate != "" {
			cover = candidate
			break
		}
	}
	episodes := 0
	for _, value := range []any{drama.TotalEpisode, drama.TotalEpisodeSnake, drama.EpisodeCount, drama.EpisodeCountSnake, drama.ChapterCount, drama.ChapterCountSnake, drama.Total, drama.Episodes} {
		if count, _ := strconv.Atoi(NativeText(value)); count > episodes {
			episodes = count
		}
	}
	source, sourceID, _ := SplitProviderDramaID(drama.ID)
	return LibraryDrama{MetadataSchema: 1, ID: drama.ID, Source: source, SourceID: sourceID, Title: drama.DisplayTitle(),
		Description: FirstNonEmpty(drama.Desc, drama.Intro), Cover: cover, Episodes: episodes,
		Category: nativeDramaCategory(drama), Subtitle: FirstNonEmpty(drama.Subtitle, drama.Remark), VIP: drama.VIP,
		Heat: drama.Heat, Views: drama.Views, OnlineDate: ProviderReleaseDate(drama.OnlineDate), Score: NativeDramaScore(drama.Score),
		Tags: append([]string(nil), drama.Tags...), ReleaseStatus: drama.ReleaseStatus, Badge: drama.Badge}
}

func NativeDramaScore(score string) string {
	score = strings.TrimSpace(strings.TrimSuffix(strings.TrimPrefix(strings.TrimSpace(score), "评分"), "分"))
	value, err := strconv.ParseFloat(score, 64)
	if err != nil || !(value > 0 && value <= 10) {
		return ""
	}
	return strconv.FormatFloat(value, 'f', 1, 64)
}

func nativeDramaCategory(drama Drama) string {
	category := FirstNonEmpty(drama.CategoryName, drama.CategoryNameSnake, drama.TypeName, drama.TypeNameSnake, drama.SortName, drama.SortNameSnake, drama.Category)
	if category != "" {
		return category
	}
	switch drama.ChannelName {
	case "真人剧", "短剧", "漫剧", "AI 剧", "AI剧", "AI 短剧", "AI 漫剧", "AI 换脸", "AI 魔改":
		return drama.ChannelName
	}
	return ""
}

func newNativeEngine(directory, cache, downloads string) (*nativeEngine, error) {
	if !filepath.IsAbs(directory) {
		return nil, errors.New("应用数据目录无效")
	}
	if !filepath.IsAbs(cache) {
		return nil, errors.New("应用缓存目录无效")
	}
	if err := os.MkdirAll(directory, 0700); err != nil {
		return nil, err
	}
	if err := os.MkdirAll(cache, 0700); err != nil {
		return nil, err
	}
	moveLegacyNativeCache(directory, cache)
	cfg := DefaultConfig()
	cfg.dataDir = directory
	cfg.cacheDir = cache
	router := &proxyRouter{}
	d := &Downloader{cfg: cfg, providerHosts: map[string]string{}, proxyRouter: router,
		limiter: newRequestLimiter(3, 0), diagnostics: newDiagnosticLog(directory)}
	router.record = d.recordDiagnostic
	transport := newCoreTransport(router.proxy, cfg.InsecureTLS)
	resolver := newDNSResolver(transport)
	cdn := newCDNTransport(transport, resolver)
	cdn.record = d.recordDiagnostic
	loadNetworkDNSState(filepath.Join(directory, "network-dns.json"), resolver)
	browser := newHuangguoBrowserTransport(cdn, d)
	httpTransport := newHTTP3Fallback(browser, cdn)
	d.client = &http.Client{Transport: httpTransport, Timeout: 45 * time.Second,
		CheckRedirect: func(request *http.Request, via []*http.Request) error {
			if len(via) >= 10 {
				return errors.New("站源重定向次数过多")
			}
			if len(via) > 0 && !strings.EqualFold(request.URL.Host, via[0].URL.Host) {
				request.Header.Del("X-Preview-Token")
			}
			return nil
		}}
	engine := &nativeEngine{downloader: d, directory: directory, cacheDirectory: cache, defaultDownloads: nativeDefaultDownloads(directory), catalogs: map[string][]LibraryDrama{}, catalogStates: map[string]nativeCatalogState{}}
	if filepath.IsAbs(downloads) {
		engine.defaultDownloads = filepath.Clean(downloads)
	}
	d.siteChanged = engine.siteChanged
	d.loadModules()
	go engine.persistDNS(resolver)
	engine.loadResourceSettings()
	d.loadRankingCache()
	engine.loadCatalogCache()
	engine.covers = newNativeCoverCache(cache, d)
	engine.downloads = newNativeDownloads(engine)
	engine.initVideoDiskCache()
	return engine, nil
}

func (engine *nativeEngine) prewarmNetwork(sources []string) {
	network, ok := engine.downloader.client.Transport.(*http3FallbackTransport)
	if !ok {
		return
	}
	seen := map[string]bool{}
	for _, source := range sources {
		if len(seen) >= 3 {
			break
		}
		address, err := url.Parse(engine.downloader.BaseURL(source))
		if err != nil || address.Scheme != "https" || !isPublicDNSName(address.Hostname()) ||
			address.User != nil || seen[address.Host] {
			continue
		}
		seen[address.Host] = true
		address.Path, address.RawPath, address.RawQuery, address.Fragment, address.ForceQuery = "/", "", "", "", false
		go network.cdn.prewarm(network.tcp, source, address.String())
	}
}

func (engine *nativeEngine) persistDNS(resolver *dnsResolver) {
	ticker := time.NewTicker(5 * time.Minute)
	defer ticker.Stop()
	for range ticker.C {
		engine.dnsStateMu.Lock()
		saveNetworkDNSState(filepath.Join(engine.directory, "network-dns.json"), resolver)
		engine.dnsStateMu.Unlock()
	}
}

func NativeRequest(raw string) (result string) {
	defer func() {
		if recover() != nil {
			result = `{"ok":false,"error":"本地核心处理失败，请重试"}`
		}
	}()
	input := nativeInput{Settings: defaultResourceSettings()}
	if len(raw) > 1<<20 || json.Unmarshal([]byte(raw), &input) != nil {
		return `{"ok":false,"error":"请求格式无效"}`
	}
	data, err := nativeDispatch(input)
	envelope := map[string]any{"ok": err == nil}
	if err != nil {
		envelope["error"] = PublicError(err).Error()
		if errors.Is(err, errNativeLocalFile) {
			envelope["code"] = "local_media"
		}
		if errors.Is(err, ErrSourceLogin) {
			envelope["code"] = "source_login"
		}
		var failure sourceResponseError
		if errors.As(err, &failure) && failure.code != "" {
			envelope["code"] = failure.code
			envelope["status"] = failure.status
			if failure.code == sourceChallengeCode {
				envelope["origin"] = failure.origin
			}
		}
		if errors.Is(err, ErrSourceUnavailable) {
			envelope["code"] = "source_unavailable"
		}
		var backoff *RequestBackoff
		if errors.As(err, &backoff) {
			envelope["retryAt"] = backoff.until
		}
	} else {
		envelope["data"] = data
	}
	body, marshalErr := json.Marshal(envelope)
	if marshalErr != nil {
		return `{"ok":false,"error":"无法读取站源返回的数据"}`
	}
	return string(body)
}

func nativeDispatch(input nativeInput) (any, error) {
	if err := nativeAuthorizeInput(input); err != nil {
		return nil, err
	}
	nativeState.Lock()
	if input.Action == "initialize" {
		if nativeState.engine == nil {
			engine, err := newNativeEngine(input.Directory, input.Cache, input.Downloads)
			if err != nil {
				nativeState.Unlock()
				return nil, err
			}
			nativeState.engine = engine
			startPlatformNetworkMonitor(engine.downloader)
		}
		engine := nativeState.engine
		nativeState.Unlock()

		_, _ = engine.netdiskInit()
		engine.tvboxEnsureLoaded()
		return map[string]any{"version": "0.2.17", "standalone": true, "sources": engine.sourceList()}, nil
	}
	engine := nativeState.engine
	nativeState.Unlock()
	if engine == nil {
		return nil, errors.New("应用核心尚未就绪，请重新打开应用")
	}
	duration := 60 * time.Second
	if input.Action == "moveDownloads" || input.Action == "deleteAllData" {
		duration = 10 * time.Minute
	} else if input.Action == "cacheDownloadDanmaku" {
		duration = 2 * time.Minute
	} else if input.Action == "danmaku" {
		duration = 10 * time.Second
	} else if input.Action == "preload" || input.Action == "warmPlayback" {
		duration = 15 * time.Second
		if input.Action == "preload" && input.Foreground && input.ResolveOnly {
			duration = 30 * time.Second
		}
	}
	ctx, cancel := context.WithTimeout(context.Background(), duration)
	defer cancel()
	trackedRead := input.Action == "danmaku" || input.Action == "preload"
	switch input.Action {
	case "warmPlayback":
		trackedRead = input.Session != "" || input.Sequence != 0
	case "catalog", "catalogNumberedPage", "categories", "detail":
		trackedRead = input.Session != ""
		if input.Background {
			ctx = context.WithValue(ctx, lowPriorityRequestKey{}, true)
		}
	case "suggestions", "recommendations", "metadata", "cover":
		trackedRead = input.Session != ""
	}
	if trackedRead {
		work, finish, err := engine.beginRead(ctx, input)
		if err != nil {
			return nil, err
		}
		defer finish()
		ctx = work
	}
	switch input.Action {
	case "recordVideoDiagnostic":
		if engine.downloader == nil || engine.downloader.diagnostics == nil {
			return true, nil
		}
		message := Truncate(redactErrorString(input.Message), 4096)
		return true, engine.downloader.diagnostics.write(diagnosticEvent{
			Event: "video.decoder", Level: "info", Message: message,
		})
	case "networkChanged", "resetNetwork":
		reason := input.Reason
		if input.Action == "networkChanged" {
			reason = "network_changed"
		} else if reason == "resumed" {
			engine.downloader.client.CloseIdleConnections()
			return true, nil
		} else if reason != "network_changed" {
			reason = "manual"
		}
		engine.resetNetwork()
		engine.downloader.recordDiagnostic(diagnosticEvent{Event: "network.reset", Level: "info", Message: "reason=" + reason})
		return true, nil
	case "prewarmNetwork":
		engine.prewarmNetwork(input.AllowedSources)
		return true, nil
	case "updateSystemProxy":
		changed, err := engine.updateSystemProxy(input.SystemProxy)
		return map[string]bool{"changed": changed}, err
	case "resourceSettings":
		return engine.resourceSettings(), nil
	case "saveResourceSettings":
		return engine.saveResourceSettings(input.Settings)
	case "controlDownloadBatch":
		return engine.downloads.controlBatch(ctx, input.JobIDs, input.Command)
	case "preload":
		return engine.nativePreload(ctx, input)
	case "warmPlayback":
		return engine.nativeWarmPlayback(ctx, input.PlaybackSession, input.TargetSeconds)
	case "pinPlayback":
		return true, engine.nativePinPlayback(input.PlaybackSession)
	case "danmaku":
		return engine.nativeDanmaku(ctx, input)
	case "cancelRead":
		engine.cancelRead(input)
		return true, nil
	case "recommendations":
		return engine.nativeRecommendations(ctx, input)
	case "cachedRecommendations":
		return engine.cachedRecommendations(nativeActionSource(input), input.Category)
	case "modules":
		items, err := engine.modules()
		return map[string]any{"items": items}, err
	case "moduleSiteRecovery":
		return engine.moduleSiteRecovery(ctx, input)

	case "netdiskStatus":
		return engine.netdiskStatus()
	case "netdiskLogin":
		return engine.netdiskLoginStart(ctx)
	case "netdiskLoginPoll":
		return engine.netdiskLoginPoll(ctx, input.Session)
	case "netdiskSetCookie":
		return engine.netdiskSetCookie(input.Source, input.Token)
	case "netdiskLogout":
		return engine.netdiskLogout(input.Source)
	case "netdiskShare":
		return engine.netdiskShare(ctx, input.URL)
	case "netdiskPlay":
		return engine.netdiskPlay(ctx, input.URL, input.Index)
	case "netdiskInfo":
		return engine.netdiskInfo(), nil
	case "netdiskOpenShare":
		return engine.netdiskOpenShare(ctx, input.URL)
	case "netdiskCleanup":
		return engine.netdiskCleanup(ctx)
	case "customAction":
		return engine.customAction(ctx, input)
	case "tvboxStatus":
		return engine.tvboxStatus(), nil
	case "tvboxSubscribe":
		res, err := engine.tvboxSubscribe(ctx, input.URL, input.Command)
		if err != nil {
			return nil, err
		}
		res["sources"] = engine.sourceList()
		return res, nil
	case "tvboxClear":
		res, err := engine.tvboxClear(input.URL)
		if err != nil {
			return nil, err
		}
		res["sources"] = engine.sourceList()
		return res, nil
	case "spiderBridge":
		return engine.setSpiderBridge(input.Index), nil
	case "renderBridge":
		return setRenderBridge(input.Index, input.Token)
	case "sourceChallengeUrl":
		return map[string]any{"url": engine.sourceChallengeURL(input.Source, input.URL)}, nil
	case "setSourceNetworkMode":
		return engine.setSourceNetworkMode(input.Source, input.URL)
	case "moduleIndex":
		if input.Command == "repository" {
			mirror := strings.TrimSpace(input.URL)
			if mirror == "" {
				return engine.moduleStore(ctx)
			}
			return engine.repositoryIndex(ctx, mirror)
		}
		engine.setIndexMirror(input.URL)
		return engine.moduleStore(ctx, input.URL)
	case "prepareModule":
		mirrors := []string{""}
		if input.Mirror != nil {
			mirrors[0] = strings.TrimSpace(*input.Mirror)
		} else if mirror := engine.indexMirror(); mirror != "" {
			mirrors = []string{mirror, ""}
		}
		return engine.prepareModule(ctx, input.File, input.URL, input.Source, input.Bundled, mirrors...)
	case "installModule":
		return engine.installModule(input.Token)
	case "uninstallModule":
		return engine.uninstallModule(input.Source)
	case "moduleDiagnostics":
		return engine.moduleDiagnostics(input.Source, input.Command)
	case "moduleRead":
		return engine.moduleRead(input.Source)
	case "moduleRestore":
		return engine.moduleRestore(input.Source)
	case "moduleWrite":
		return engine.moduleWrite(input.Source, input.Code, input.Manifest)
	case "sourceDevices":
		return engine.sourceDevices(ctx, nativeActionSource(input), input.Command == "register")
	case "soraniAccount", "sourceAccount":
		return engine.sourceAccount(ctx, nativeActionSource(input), input.Command, input.Account)
	case "rankingBoards":
		boards := []RankingBoard{}
		for _, board := range allRankingBoards() {
			if nativeSourceAvailable(board.Source) {
				boards = append(boards, board)
			}
		}
		return map[string]any{"items": boards}, nil
	case "rankings":
		return engine.nativeRanking(ctx, input)
	case "suggestions":
		items, err := engine.suggestions(ctx, nativeActionSource(input), input.Query)
		return map[string]any{"items": items}, err
	case "downloadDirectory":
		engine.downloads.mu.Lock()
		root := engine.downloads.root
		engine.downloads.mu.Unlock()
		return map[string]string{"directory": root}, nil
	case "storage":
		return engine.storage()
	case "cache":
		return map[string]int64{"bytes": engine.cacheBytes()}, nil
	case "videoCache":
		if input.VideoCacheBytes != nil {
			if err := engine.videoDisk.setCapacity(*input.VideoCacheBytes); err != nil {
				return nil, err
			}
		}
		return engine.videoDisk.info(), nil
	case "clearCache":
		return true, engine.clearCache()
	case "deleteAllData":
		leftover, err := engine.deleteDataWithSiteAccess()
		return map[string]any{"leftover": leftover}, err
	case "moveDownloads":
		leftover, reason, err := engine.moveDownloads(ctx, input.Directory)
		return map[string]string{"leftover": leftover, "leftoverReason": reason}, err
	case "workLease":
		count, err := engine.workLease(input.JobID, input.Command)
		return map[string]int{"count": count}, err
	case "downloads":
		return engine.downloads.snapshotSince(input.Since)
	case "automaticDownloadConditions":
		engine.downloads.updateAutomaticConditions(input.OnWifi, input.Charging)
		return true, nil
	case "playbackCache":
		return engine.nativePlaybackCache(ctx, input)
	case "enqueueDownloads":
		input.CacheOwner = ""
		if input.DownloadOrigin == nativePlaybackCacheOrigin {
			input.DownloadOrigin = ""
		}
		added, err := engine.downloads.enqueueContext(ctx, input)
		return map[string]int{"added": added}, err
	case "controlDownloads":
		return true, engine.downloads.control(input.JobID, input.Command)
	case "linkDownload":
		return engine.nativeLinkDownload(ctx, input)
	case "beginConversion":
		return engine.downloads.beginConversion(input.JobID)
	case "finishConversion":
		return true, engine.downloads.finishConversion(input.JobID, input.Command, input.DurationMS)
	case "cacheDownloadDanmaku":
		return engine.cacheDownloadDanmaku(ctx, input.JobID, input.DurationMS)
	case "localPlayback":
		plan, _, err := engine.downloads.localPlan(input.Drama.ID, input.Index)
		if err == nil {
			plan = engine.attachLocalPlayback(ctx, plan, input.Drama.ID, input.Index)
		}
		return plan, err
	case "catalog":
		return engine.nativeCatalog(ctx, input)
	case "catalogNumberedPage":
		return engine.nativeNumberedCatalog(ctx, input)
	case "cached":
		if !ValidNativeCategory(canonicalProviderSource(input.Source), input.Category) {
			return nil, errors.New("内容分类无效")
		}
		key := nativeCatalogKey(input.Source, input.Category)
		return engine.readCatalogCache(key, input.AllCategories && input.Category == "", false), nil
	case "categories":
		items, err := engine.nativeCategories(ctx, input.Source, input.Force)
		return map[string]any{"items": items}, err

	case "filters":
		items, err := engine.nativeFilters(ctx, input.Source)
		return map[string]any{"items": items}, err
	case "cover":
		return engine.loadCover(ctx, input.Drama, input.Force, input.Thumbnail)
	case "prepareCover":
		return engine.prepareCover(ctx, input.Drama)
	case "detail":
		return engine.nativeDetail(ctx, input.Drama)
	case "comments":
		return engine.nativeComments(ctx, input.Drama, input.Cursor)
	case "liveImage":
		return engine.loadLiveImage(ctx, input.Source, input.Command, input.URL)
	case "liveCategories":
		return engine.nativeLiveCategories(ctx, input.Source)
	case "liveRooms":
		return engine.nativeLiveRooms(ctx, input.Source, input.Category)
	case "liveDirectory", "liveRoomOptions", "liveMedia":
		return engine.nativeLiveCommand(ctx, input)
	case "moduleHealth":
		return map[string]any{"items": engine.health.snapshot(engine.directory, input.AllowedSources)}, nil
	case "probeModule":
		return engine.probeModule(ctx, input.Source)
	case "probeModules":
		engine.probeModules(input.AllowedSources)
		return map[string]bool{"ok": true}, nil
	case "searchElsewhere":
		return engine.nativeAlternateDetail(ctx, input)
	case "seasons":
		return engine.nativeSeasons(ctx, input.Drama)
	case "metadata":
		return engine.nativeMetadata(ctx, input.Drama)
	case "followCheck":
		return engine.nativeFollowCheck(ctx, input.Drama, input.Force)
	case "followSeasons":
		return engine.nativeFollowSeasons(ctx, input.Drama, input.Force)
	case "resolve", "fallback":
		playback, finish, err := engine.nativeBeginPlayback(ctx, input.Sequence)
		if err != nil {
			return nil, err
		}
		defer finish()
		if input.Action == "fallback" {
			return engine.nativeNextPlayback(playback, input.Session)
		}
		return engine.nativeResolve(playback, input)
	case "cancelPlayback":
		engine.nativeCancelPlayback(input.Sequence)
		return true, nil
	case "release":
		engine.nativeReleasePlayback(input.Session)
		return true, nil
	case "cast":
		return engine.nativeCast(ctx, input)
	default:
		return nil, errors.New("不支持的应用操作")
	}
}

func (engine *nativeEngine) setIndexMirror(address string) {
	engine.mirrorMu.Lock()
	engine.mirrorURL = strings.TrimSpace(address)
	engine.mirrorMu.Unlock()
}

func (engine *nativeEngine) indexMirror() string {
	engine.mirrorMu.Lock()
	defer engine.mirrorMu.Unlock()
	return engine.mirrorURL
}

func (engine *nativeEngine) nativeCatalog(ctx context.Context, input nativeInput) (nativeCatalogResult, error) {
	source := canonicalProviderSource(input.Source)
	if !registeredProviderSource(source) {
		return nativeCatalogResult{}, errors.New("请选择有效站源")
	}
	category := strings.TrimSpace(input.Category)
	query := strings.TrimSpace(input.Query)
	if query != "" {
		if !ValidNativeSearchCategory(source, category) {
			return nativeCatalogResult{}, errors.New("搜索分类无效")
		}
	} else if !ValidNativeCategory(source, category) {
		return nativeCatalogResult{}, errors.New("内容分类无效")
	}
	cacheKey := nativeCatalogKey(source, category)
	if err := ctx.Err(); err != nil {
		return nativeCatalogResult{}, err
	}
	page := max(1, input.Page)
	if query == "" {
		if retried, err := engine.retryCatalogSave(); retried {
			cached := engine.nativeCached(cacheKey)
			if err != nil || len(cached.Items) > 0 {
				return cached, nil
			}
		}
	}
	if query == "" && page == 1 && !input.Force {
		if cached := engine.readCatalogCache(cacheKey, false, true); cached.Fresh {
			return cached, nil
		}
	}
	d := engine.downloader
	result := nativeCatalogResult{Items: []LibraryDrama{}, Page: page}
	registered, hasProvider := d.provider(source)
	started := time.Now()
	if searcher, ok := providerAs[CategorySearcher](registered); ok && query != "" {
		items, more, warning, err := searcher.SearchInCategory(ctx, page, query, category)
		if err != nil {
			return result, err
		}
		for _, drama := range items {
			result.Items = append(result.Items, NativeNormalize(drama))
		}
		result.Warning, result.HasMore = warning, more
		if warning == "" {
			engine.recordCatalogSuccess(source, started)
		}
		return result, nil
	}
	if searcher, ok := providerAs[WarningSearcher](registered); ok && query != "" {
		items, more, warning, err := searcher.SearchWithWarning(ctx, page, query)
		if err != nil {
			return result, err
		}
		for _, drama := range items {
			result.Items = append(result.Items, NativeNormalize(drama))
		}
		result.Warning, result.HasMore = warning, more
		if warning == "" {
			engine.recordCatalogSuccess(source, started)
		}
		return result, nil
	}
	if searcher, ok := providerAs[Searcher](registered); ok && query != "" {
		items, more, err := searcher.Search(ctx, page, query)
		if err != nil {
			return result, err
		}
		for _, drama := range items {
			result.Items = append(result.Items, NativeNormalize(drama))
		}
		result.HasMore = more
		engine.recordCatalogSuccess(source, started)
		return result, nil
	}
	if query != "" {
		engine.mu.Lock()
		items := engine.catalogs[source]
		engine.mu.Unlock()
		words := strings.Fields(query)
		for i, word := range words {
			words[i] = NativeSearchText(word)
		}
		for _, item := range items {
			text := engine.dramaSearchText(item)
			matches := true
			for _, word := range words {
				if !strings.Contains(text, word) {
					matches = false
					break
				}
			}
			if matches {
				result.Items = append(result.Items, item)
			}
		}
		result.LocalSearch = true
		return result, nil
	}
	unlock, lockErr := engine.lockSourceCatalog(ctx, source)
	if lockErr != nil {
		return nativeCatalogResult{}, lockErr
	}
	defer unlock()
	if err := ctx.Err(); err != nil {
		return result, err
	}
	var items []Drama
	var err error
	if !hasProvider {
		return result, errors.New("请选择有效站源")
	}
	descriptor := registered.Descriptor()
	allowEmptyCatalog := descriptor.AllowEmptyCatalog
	if descriptor.ContinuousFeed {
		engine.mu.Lock()
		known := make(map[string]bool, len(engine.catalogs[cacheKey]))
		for _, drama := range engine.catalogs[cacheKey] {
			known[drama.ID] = true
		}
		engine.mu.Unlock()
		ctx = context.WithValue(ctx, LibraryKnownKey{}, known)
		if page > 1 {
			ctx = context.WithValue(ctx, LibraryMoreKey{}, true)
		}
	}
	started = time.Now()
	items, result.HasMore, result.Pagination, err = engine.readCatalogPage(ctx, source, category, page, registered)
	if err != nil && len(items) == 0 {
		return result, err
	}
	if len(items) == 0 && page == 1 && !allowEmptyCatalog {
		return result, errors.New("站源暂未返回剧集，请稍后刷新")
	}
	if err != nil {
		result.Warning = PublicError(err).Error()
	}
	result.Items = normalizeCatalogItems(items)
	if err == nil {
		engine.recordCatalogSuccess(source, started)
	}
	engine.saveCatalogCache(cacheKey, &result)
	return result, nil
}

func (engine *nativeEngine) nativeDetail(ctx context.Context, drama LibraryDrama) (any, error) {
	source, sourceID, valid := SplitProviderDramaID(drama.ID)
	if !valid {
		return nil, errors.New("剧集信息无效，请刷新剧库")
	}
	p, ok := engine.downloader.provider(source)
	if !ok {
		return nil, errors.New("请选择有效站源")
	}
	raw, chapters, err := p.Detail(ctx, sourceID)
	if err := ctx.Err(); err != nil {
		return nil, err
	}

	if _, isTVBox := p.(*tvboxProvider); isTVBox && (err != nil || len(chapters) == 0) {
		// 订阅里的 jar 站源多半是聚合站：列表条目只是"去别处搜这个词"的占位符，
		// detailContent 返回空。用片名到其它站源搜一遍，命中就换成真实站源。
		altSource, altID, altRaw, altChapters, ok := engine.nativeSearchElsewhere(ctx, drama.Title, source)
		if err := ctx.Err(); err != nil {
			return nil, err
		}
		if ok {
			raw, chapters, err = altRaw, altChapters, nil
			source, sourceID = altSource, altID
		} else if err != nil || len(chapters) == 0 {
			return nil, errors.New("该剧在饭太硬里只有条目、没有分集，其它站源也没搜到同名资源")
		}
	}
	if err != nil {
		return nil, err
	}
	if len(chapters) == 0 {
		return nil, errors.New("该剧暂时没有可播放的分集")
	}
	if raw.ID == drama.ID {
		drama = mergeNativeDetailMetadata(drama, NativeNormalize(raw))
	}
	drama.Source, drama.SourceID, drama.Episodes = source, sourceID, len(chapters)
	if p.Descriptor().KeepDetailEpisodes {
		drama.Episodes = max(drama.Episodes, NativeNormalize(raw).Episodes)
	}
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	warning := ""
	if err := engine.saveDetailMetadata(drama); err != nil {
		warning = err.Error()
	}
	return map[string]any{"drama": drama, "chapters": chapters, "warning": warning}, nil
}

func (engine *nativeEngine) nativeComments(ctx context.Context, drama LibraryDrama, cursor string) (any, error) {
	source, _, valid := SplitProviderDramaID(drama.ID)
	if !valid {
		return nil, errors.New("剧集信息无效，请刷新剧库")
	}
	p, ok := engine.downloader.provider(source)
	if !ok {
		return nil, errors.New("请选择有效站源")
	}
	comments, ok := providerAs[CommentProvider](p)
	if !ok {
		return nil, errors.New("当前站源不支持评论")
	}
	page, err := comments.Comments(ctx, drama, cursor)
	if err != nil {
		return nil, err
	}
	sort.SliceStable(page.Items, func(i, j int) bool {
		return page.Items[i].TimeMS > page.Items[j].TimeMS
	})
	return page, nil
}

func (engine *nativeEngine) nativeLiveCategories(ctx context.Context, source string) (any, error) {
	p, ok := engine.downloader.provider(source)
	if !ok {
		return nil, errors.New("请选择有效站源")
	}
	live, ok := providerAs[LiveProvider](p)
	if !ok {
		return nil, errors.New("当前站源不支持直播")
	}
	items, err := live.LiveCategories(ctx)
	if err != nil {
		return nil, err
	}
	return map[string]any{"items": items}, nil
}

func (engine *nativeEngine) nativeLiveRooms(ctx context.Context, source, category string) (any, error) {
	p, ok := engine.downloader.provider(source)
	if !ok {
		return nil, errors.New("请选择有效站源")
	}
	live, ok := providerAs[LiveProvider](p)
	if !ok {
		return nil, errors.New("当前站源不支持直播")
	}
	items, err := live.LiveRooms(ctx, category)
	if err != nil {
		return nil, err
	}
	return map[string]any{"items": items}, nil
}

func (engine *nativeEngine) nativeLiveCommand(ctx context.Context, input nativeInput) (any, error) {
	p, ok := engine.downloader.provider(input.Source)
	if !ok {
		return nil, errors.New("请选择有效站源")
	}
	live, ok := providerAs[LiveProvider](p)
	if !ok {
		return nil, errors.New("当前站源不支持直播")
	}
	switch input.Action {
	case "liveDirectory":
		request := LiveDirectoryRequest{
			Category: input.Category, Query: strings.TrimSpace(input.Query),
			Page: max(1, input.Page), PageSize: min(100, max(1, input.PageSize)),
			Cursor: input.Cursor, Recommended: input.Command == "recommended",
			Anchors: input.Command == "anchors",
		}
		if pager, ok := p.(LiveDirectoryProvider); ok {
			page, err := pager.LiveDirectory(ctx, request)
			if page != nil || err != nil {
				return page, err
			}
		}
		if request.Query != "" || request.Recommended || request.Anchors {
			return map[string]bool{"supported": false}, nil
		}
		if request.Page > 1 || request.Cursor != "" {
			return LiveDirectoryPage{}, nil
		}
		rooms, err := live.LiveRooms(ctx, request.Category)
		return LiveDirectoryPage{Rooms: rooms}, err
	case "liveRoomOptions":
		if input.Command == "superChats" {
			var items []LiveSuperChat
			if provider, ok := p.(LiveSuperChatProvider); ok {
				var err error
				items, err = provider.LiveSuperChats(ctx, input.Room)
				if err != nil {
					return nil, err
				}
			}
			if len(items) > 50 {
				items = items[len(items)-50:]
			}
			return map[string]any{"supported": items != nil, "items": items}, nil
		}
		if input.Command == "status" {
			var status *bool
			if provider, ok := p.(LiveStatusProvider); ok {
				var err error
				status, err = provider.LiveStatus(ctx, input.Room)
				if err != nil {
					return nil, err
				}
			}
			return map[string]any{"liveStatus": status}, nil
		}
		var qualities []LiveQuality
		if provider, ok := p.(LiveQualityProvider); ok {
			var err error
			qualities, err = provider.LiveQualities(ctx, input.Room)
			if err != nil {
				return nil, err
			}
		}
		return map[string]any{"qualities": qualities}, nil
	}
	if input.Command == "recording" {
		var media *LiveMedia
		if provider, ok := p.(LiveRecordingProvider); ok {
			var err error
			media, err = provider.LiveRoomDetailForRecording(ctx, input.Room, input.LiveQuality)
			if err != nil {
				return nil, err
			}
		}
		return map[string]any{"media": media}, nil
	}
	if input.Command == "recover" {
		if provider, ok := p.(LiveRecoveryProvider); ok {
			media, err := provider.LiveMediaForRecovery(ctx, input.Room, input.LiveQuality)
			if media != nil || err != nil {
				return media, err
			}
		}
	}
	if input.LiveQuality != "" {
		if provider, ok := p.(LiveQualityProvider); ok {
			media, err := provider.LiveMediaByQuality(ctx, input.Room, input.LiveQuality)
			if media != nil || err != nil {
				return media, err
			}
		}
	}
	return live.LiveMedia(ctx, input.Room)
}

type nativeAlternateResult struct {
	Source   string       `json:"source"`
	SourceID string       `json:"sourceId"`
	Drama    LibraryDrama `json:"drama"`
	Chapters []Chapter    `json:"chapters"`
}

func (engine *nativeEngine) nativeAlternateDetail(ctx context.Context, input nativeInput) (any, error) {
	if len(input.AllowedSources) == 0 {
		return map[string]any{}, nil
	}
	source, id, raw, chapters, ok := engine.nativeSearchElsewhere(ctx, input.Query, input.Source, input.AllowedSources...)
	if !ok {
		return map[string]any{}, nil
	}
	drama := NativeNormalize(raw)
	drama.Source, drama.SourceID, drama.Episodes = source, id, len(chapters)
	result := nativeAlternateResult{Source: source, SourceID: id, Drama: drama, Chapters: chapters}
	return map[string]any{"items": []nativeAlternateResult{result}}, nil
}

// nativeSearchElsewhere 用片名去其它站源找一部能播的剧，给聚合型订阅源兜底。
func (engine *nativeEngine) nativeSearchElsewhere(ctx context.Context, title, skipSource string, allowed ...string) (string, string, Drama, []Chapter, bool) {
	title = strings.TrimSpace(title)
	want := NativeSearchText(title)
	if want == "" {
		return "", "", Drama{}, nil, false
	}
	// 兜底搜索最多花 15 秒，别让一次点开详情卡住整个界面。
	searchCtx, cancel := context.WithTimeout(ctx, 15*time.Second)
	defer cancel()
	descriptors := registeredDescriptors()
	if len(allowed) > 0 {
		engine.health.snapshot(engine.directory, nil)
		descriptors = engine.health.order(descriptors, allowed)
	}
	for _, descriptor := range descriptors {
		if searchCtx.Err() != nil {
			break
		}
		if descriptor.ID == canonicalProviderSource(skipSource) || descriptor.Group == "tvbox" {
			continue
		}
		p, ok := engine.downloader.provider(descriptor.ID)
		if !ok {
			continue
		}
		searcher, ok := providerAs[Searcher](p)
		if !ok {
			continue
		}
		providerCtx := searchCtx
		cancelProvider := func() {}
		if len(allowed) > 0 {
			providerCtx, cancelProvider = context.WithTimeout(searchCtx, 4*time.Second)
		}
		items, _, err := searcher.Search(providerCtx, 1, title)
		cancelProvider()
		if err != nil || len(items) == 0 {
			continue
		}
		for _, item := range items {
			candidate := NativeSearchText(item.Title)
			if (len(allowed) > 0 && candidate != want) ||
				(len(allowed) == 0 && !strings.Contains(candidate, want)) {
				continue
			}
			itemSource, sourceID, valid := SplitProviderDramaID(item.ID)
			if !valid || (len(allowed) > 0 && itemSource != descriptor.ID) {
				continue
			}
			detailCtx := searchCtx
			cancelDetail := func() {}
			if len(allowed) > 0 {
				detailCtx, cancelDetail = context.WithTimeout(searchCtx, 4*time.Second)
			}
			raw, chapters, err := p.Detail(detailCtx, sourceID)
			cancelDetail()
			if err != nil || len(chapters) == 0 {
				continue
			}
			if raw.ID == "" {
				raw.ID = item.ID
			}
			return descriptor.ID, sourceID, raw, chapters, true
		}
	}
	return "", "", Drama{}, nil, false
}

func (engine *nativeEngine) nativeResolve(ctx context.Context, input nativeInput) (nativePlan, error) {
	if nativeLinkDrama(input.Drama) {
		if engine.downloads != nil {
			if plan, found, err := engine.downloads.localPlan(input.Drama.ID, input.Index); found || err != nil {
				if err == nil {
					plan = engine.attachLocalPlayback(ctx, plan, input.Drama.ID, input.Index)
				}
				return plan, err
			}
		}
		return nativePlan{}, errors.New("本地视频不可用，请重新下载")
	}
	if _, _, valid := SplitProviderDramaID(input.Drama.ID); !valid {
		return nativePlan{}, errors.New("剧集信息无效")
	}
	if !input.Force && engine.downloads != nil {
		if plan, found, err := engine.downloads.localPlan(input.Drama.ID, input.Index); found || err != nil {
			if err == nil {
				plan = engine.attachLocalPlayback(ctx, plan, input.Drama.ID, input.Index)
			}
			return plan, err
		}
	}
	task := Task{DramaID: input.Drama.ID, DramaTitle: input.Drama.Title, Chapter: input.Chapter, Index: input.Index}
	media, err := engine.downloader.resolveProviderMedia(ctx, task)
	if err != nil {
		return nativePlan{}, err
	}
	choice := nativePlaybackChoices(media, input.Quality)
	choice.source = SourceFromDramaID(task.DramaID)
	choice.dramaID, choice.episodeIndex, choice.chapter = task.DramaID, task.Index, task.Chapter
	if p, ok := engine.downloader.provider(choice.source); ok {
		if danmaku, ok := providerAs[DanmakuProvider](p); ok {
			if series, video, valid := danmaku.DanmakuIDs(task); valid {
				choice.danmakuSource, choice.danmakuSeries, choice.danmakuVideo = p.Descriptor().ID, series, video
			}
		}
	}
	return engine.nativeOpenPlayback(ctx, choice)
}
