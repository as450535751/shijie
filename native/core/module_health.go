package core

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"time"
)

type moduleHealth struct {
	Source           string                `json:"source"`
	CheckedAt        time.Time             `json:"checkedAt"`
	OK               bool                  `json:"ok"`
	LatencyMS        int64                 `json:"latencyMs"`
	StatusCode       int                   `json:"statusCode,omitempty"`
	Failures         int                   `json:"failures,omitempty"`
	Error            string                `json:"error,omitempty"`
	Inconclusive     bool                  `json:"inconclusive,omitempty"`
	Basis            string                `json:"basis,omitempty"`
	LastSuccess      *time.Time            `json:"lastSuccess,omitempty"`
	SuccessLatencyMS int64                 `json:"successLatencyMs,omitempty"`
	Playback         *modulePlaybackHealth `json:"playback,omitempty"`
}

type moduleHealthStore struct {
	mu              sync.Mutex
	items           map[string]moduleHealth
	running         map[string]bool
	playbackRunning map[string]chan struct{}
	batch           bool
}

func (h *moduleHealthStore) initLocked(directory string) {
	if h.items != nil {
		return
	}
	h.items = map[string]moduleHealth{}
	h.running = map[string]bool{}
	h.playbackRunning = map[string]chan struct{}{}
	if raw, err := os.ReadFile(filepath.Join(directory, "module-health.json")); err == nil {
		var saved map[string]moduleHealth
		if json.Unmarshal(raw, &saved) == nil && saved != nil {
			h.items = saved
		}
	}
}

func (item moduleHealth) effective(now time.Time) moduleHealth {
	if item.LastSuccess != nil && now.Sub(*item.LastSuccess) <= 24*time.Hour {
		return moduleHealth{
			Source: item.Source, CheckedAt: *item.LastSuccess, OK: true,
			LatencyMS: item.SuccessLatencyMS, Basis: "catalog",
		}
	}
	// Rows written before explicit probe paths used only a generic GET.
	if item.Basis == "" && !item.OK {
		item.Inconclusive = true
		item.Failures = 0
		item.Error = "旧探测无法确认站源状态"
	}
	return item
}

func (item moduleHealth) display(now time.Time) moduleHealth {
	if playback := item.Playback; playback != nil {
		return moduleHealth{
			Source: item.Source, CheckedAt: playback.CheckedAt, Basis: "playback",
			OK: playback.Error == "", LatencyMS: playback.LatencyMS, Error: playback.Error,
		}
	}
	return item.effective(now)
}

func (h *moduleHealthStore) saveLocked(directory string) {
	data, err := json.Marshal(h.items)
	if err == nil {
		_ = nativeDownloadWrite(filepath.Join(directory, "module-health.json"), data)
	}
}

func (engine *nativeEngine) recordCatalogSuccess(source string, started time.Time) {
	h := &engine.health
	h.mu.Lock()
	defer h.mu.Unlock()
	h.initLocked(engine.directory)
	item := h.items[source]
	now := time.Now()
	if item.LastSuccess != nil && now.Sub(*item.LastSuccess) < time.Minute {
		return
	}
	item.Source, item.LastSuccess, item.SuccessLatencyMS = source, &now, now.Sub(started).Milliseconds()
	h.items[source] = item
	h.saveLocked(engine.directory)
}

func validHealthProbeHost(host string) bool {
	if host == "" || len(host) > 253 {
		return false
	}
	for _, label := range strings.Split(host, ".") {
		if len(label) == 0 || len(label) > 63 || label[0] == '-' || label[len(label)-1] == '-' {
			return false
		}
		for _, char := range strings.ToLower(label) {
			if (char < 'a' || char > 'z') && (char < '0' || char > '9') && char != '-' {
				return false
			}
		}
	}
	return true
}

func parseHealthProbePath(value string) (*url.URL, error) {
	parsed, err := url.Parse(value)
	if err != nil || !strings.HasPrefix(value, "/") || strings.HasPrefix(value, "//") ||
		strings.ContainsAny(value, "\\#") || parsed.Host != "" || parsed.IsAbs() {
		return nil, errors.New("healthProbePath 须为同站点的绝对路径，例如 /api/status")
	}
	return parsed, nil
}

func (h *moduleHealthStore) snapshot(directory string, sources []string) []moduleHealth {
	h.mu.Lock()
	defer h.mu.Unlock()
	h.initLocked(directory)
	out := make([]moduleHealth, 0, len(sources))
	for _, source := range sources {
		if item, ok := h.items[source]; ok {
			out = append(out, item.display(time.Now()))
		}
	}
	return out
}

func (h *moduleHealthStore) order(descriptors []SourceDescriptor, sources []string) []SourceDescriptor {
	h.mu.Lock()
	defer h.mu.Unlock()
	ordered := make([]SourceDescriptor, 0, len(sources))
	for _, descriptor := range descriptors {
		if slices.Contains(sources, descriptor.ID) {
			ordered = append(ordered, descriptor)
		}
	}
	now := time.Now()
	score := func(id string) int {
		state, ok := h.items[id]
		state = state.effective(now)
		switch {
		case !ok || state.Inconclusive || now.Sub(state.CheckedAt) > 24*time.Hour:
			return 4
		case state.Basis == "catalog" && state.LatencyMS <= 2000:
			return 0
		case state.Basis == "catalog":
			return 1
		case state.OK && state.LatencyMS <= 2000:
			return 2
		case state.OK:
			return 3
		case state.Failures < 2:
			return 5
		default:
			return 6
		}
	}
	slices.SortStableFunc(ordered, func(a, b SourceDescriptor) int { return score(a.ID) - score(b.ID) })
	return ordered
}

func (engine *nativeEngine) probeModules(sources []string) {
	h := &engine.health
	h.mu.Lock()
	h.initLocked(engine.directory)
	if h.batch {
		h.mu.Unlock()
		return
	}
	h.batch = true
	h.mu.Unlock()
	go func() {
		defer func() { h.mu.Lock(); h.batch = false; h.mu.Unlock() }()
		for _, id := range sources {
			_, _ = engine.probeModuleReachability(context.Background(), id)
		}
	}()
}

func (engine *nativeEngine) probeModuleReachability(ctx context.Context, source string) (*moduleHealth, error) {
	descriptor, ok := registeredDescriptor(source)
	if !ok {
		return nil, errNativeBuildSource
	}
	if descriptor.HealthProbe != nil && !*descriptor.HealthProbe {
		return nil, nil
	}
	p, ok := engine.downloader.provider(source)
	if !ok {
		return nil, errNativeBuildSource
	}
	addresses := append([]string{engine.downloader.BaseURL(source), descriptor.BaseURL}, descriptor.Aliases...)
	if descriptor.HealthProbeHost != "" {
		addresses = []string{"https://" + descriptor.HealthProbeHost}
	}
	var authorized *jsProvider
	var current string
	if js, ok := p.(*jsProvider); ok {
		current = js.currentSite()
		if current != "" {
			authorized = js
			addresses = []string{current}
		}
	}
	explicitPath := descriptor.HealthProbePath != ""
	var probePath *url.URL
	if explicitPath {
		var err error
		probePath, err = parseHealthProbePath(descriptor.HealthProbePath)
		if err != nil {
			return nil, err
		}
	}
	targets := make([]*url.URL, 0, 2)
	seen := map[string]bool{}
	for _, address := range addresses {
		address = strings.TrimSpace(address)
		if strings.Contains(address, ".") && validHealthProbeHost(address) {
			address = "https://" + address
		}
		target, err := url.Parse(address)
		if err != nil || (target.Scheme != "http" && target.Scheme != "https") ||
			target.Hostname() == "" || target.User != nil || seen[target.Host] {
			continue
		}
		if js, ok := p.(*jsProvider); ok && authorized == nil && !js.module.allowsHost(target.Hostname()) {
			continue
		}
		if explicitPath {
			target = target.ResolveReference(probePath)
			if authorized != nil && privateSiteRequest(target) {
				continue
			}
		} else {
			target.Path, target.RawPath = "/", ""
			target.RawQuery, target.Fragment, target.ForceQuery = "", "", false
		}
		seen[target.Host] = true
		targets = append(targets, target)
		if len(targets) == 2 {
			break
		}
	}
	if len(targets) == 0 {
		h := &engine.health
		h.mu.Lock()
		h.initLocked(engine.directory)
		state := h.items[source].effective(time.Now())
		h.mu.Unlock()
		if state.Basis == "catalog" {
			return &state, nil
		}
		return &moduleHealth{Source: source, CheckedAt: time.Now(),
			Inconclusive: true, Error: "站源未声明可探测的地址"}, nil
	}
	h := &engine.health
	h.mu.Lock()
	h.initLocked(engine.directory)
	last, exists := h.items[source]
	interval := 30 * time.Minute * time.Duration(1<<min(max(last.Failures-2, 0), 3))
	if h.running[source] || (exists && time.Since(last.CheckedAt) < interval) {
		h.mu.Unlock()
		if exists {
			current := last.effective(time.Now())
			return &current, nil
		}
		return nil, nil
	}
	h.running[source] = true
	h.mu.Unlock()

	ctx, cancel := context.WithTimeout(withProxySource(ctx, source), 8*time.Second)
	defer cancel()
	result := moduleHealth{Source: source, Basis: "probe", Inconclusive: !explicitPath}
	var responseSeen bool
	for i, target := range targets {
		started := time.Now()
		attempt := ctx
		cancelAttempt := func() {}
		if i == 0 && len(targets) > 1 {
			attempt, cancelAttempt = context.WithTimeout(ctx, 4*time.Second)
		}
		request, err := http.NewRequestWithContext(attempt, http.MethodGet, target.String(), nil)
		if err != nil {
			cancelAttempt()
			continue
		}
		request.Header.Set("User-Agent", UserAgent)
		request.Header.Set("Referer", target.Scheme+"://"+target.Host+"/")
		base := engine.downloader.client
		if authorized != nil {
			if authorized.currentSite() != current {
				cancelAttempt()
				break
			}
			base = authorized.siteGrantClient()
		}
		client := *base
		client.Jar = nil
		client.CheckRedirect = func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }
		response, err := client.Do(request)
		if err != nil {
			cancelAttempt()
			if !responseSeen {
				result.Error = "连接失败或超时"
			}
			continue
		}
		body, readErr := io.ReadAll(io.LimitReader(response.Body, 64<<10))
		_ = response.Body.Close()
		cancelAttempt()
		status := response.StatusCode
		failure := inspectSourceResponse(response, body)
		ok := status >= 200 && status < 300 && !failure.blocked() && readErr == nil
		if failure.blocked() || failure.code == sourceRateLimitCode {
			result.LatencyMS = time.Since(started).Milliseconds()
			result.StatusCode = status
			result.Inconclusive = true
			result.Error = failure.Error()
			break
		}
		// Keep the more informative response if an alias only returns a 5xx.
		if responseSeen && result.Inconclusive && status >= 500 {
			continue
		}
		responseSeen = true
		result.LatencyMS = time.Since(started).Milliseconds()
		result.StatusCode = status
		result.OK = ok
		if result.OK {
			result.Inconclusive = false
			result.Error = ""
			break
		}
		if !explicitPath || response.StatusCode < 500 {
			result.Inconclusive = true
			result.Error = "探测地址已响应，未能确认站源状态"
		} else {
			result.Error = "探测接口返回异常状态"
		}
	}
	result.CheckedAt = time.Now()
	if !result.OK && !result.Inconclusive {
		result.Failures = last.effective(result.CheckedAt).Failures + 1
	} else if !result.OK && result.StatusCode == 0 {
		result.Error = "未能访问站点首页，站源状态待确认"
	}

	h.mu.Lock()
	defer h.mu.Unlock()
	delete(h.running, source)
	if js, ok := p.(*jsProvider); ok && js.currentSite() != current {
		return nil, nil
	}
	latest := h.items[source]
	result.LastSuccess, result.SuccessLatencyMS = latest.LastSuccess, latest.SuccessLatencyMS
	result.Playback = latest.Playback
	h.items[source] = result
	h.saveLocked(engine.directory)
	effective := result.effective(time.Now())
	return &effective, nil
}
