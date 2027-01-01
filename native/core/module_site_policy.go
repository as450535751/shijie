package core

import (
	"context"
	"encoding/hex"
	"encoding/json"
	"errors"
	"net/url"
	"os"
	"slices"
	"strings"
	"sync"
	"time"
)

type ModuleSiteRecovery struct {
	Enabled          bool     `json:"enabled"`
	PublishPages     []string `json:"publishPages"`
	FailureThreshold int      `json:"failureThreshold"`
	CooldownSeconds  int      `json:"cooldownSeconds"`
	ProbeConcurrency int      `json:"probeConcurrency"`
}

type nativeSiteRecovery struct {
	PublishPages []string `json:"publishPages"`
	PolicyID     string   `json:"policyId"`
	Enabled      bool     `json:"enabled"`
	Pinned       bool     `json:"pinned"`
	ActiveSite   string   `json:"activeSite"`
}

type siteAccess struct {
	PolicyID string `json:"policyId,omitempty"`
	Pin      string `json:"pin,omitempty"`
	Active   string `json:"active,omitempty"`
	Page     int    `json:"page,omitempty"`
}

type siteRecoveryState struct {
	mu        sync.Mutex
	access    siteAccess
	retired   bool
	selecting bool
	epoch     uint64
	failures  int
	after     time.Time
	flight    *siteFlight
}

func validateSiteRecovery(manifest *ModuleManifest, raw []byte) error {
	var fields map[string]json.RawMessage
	if err := json.Unmarshal(raw, &fields); err != nil {
		return err
	}
	declared, present := fields["autoSiteRecovery"]
	cfg := manifest.AutoSiteRecovery
	if !present && cfg == nil {
		return nil
	}
	if cfg == nil || !present || !manifest.HostRotation || !cfg.Enabled {
		return errors.New("autoSiteRecovery 需要 hostRotation 和 enabled 均为 true")
	}
	var options map[string]json.RawMessage
	if json.Unmarshal(declared, &options) != nil {
		return errors.New("autoSiteRecovery 配置无效")
	}
	if _, ok := options["failureThreshold"]; !ok {
		cfg.FailureThreshold = 2
	}
	if _, ok := options["cooldownSeconds"]; !ok {
		cfg.CooldownSeconds = 300
	}
	if _, ok := options["probeConcurrency"]; !ok {
		cfg.ProbeConcurrency = 3
	}
	for key := range options {
		switch key {
		case "enabled", "publishPages", "failureThreshold", "cooldownSeconds", "probeConcurrency":
		default:
			return errors.New("autoSiteRecovery 含未知字段")
		}
	}
	if cfg.FailureThreshold < 1 || cfg.FailureThreshold > 3 || cfg.CooldownSeconds < 60 || cfg.CooldownSeconds > 3600 || cfg.ProbeConcurrency < 1 || cfg.ProbeConcurrency > 3 {
		return errors.New("autoSiteRecovery 的失败阈值、冷却时间或探测并发数无效")
	}
	if len(cfg.PublishPages) < 1 || len(cfg.PublishPages) > 3 {
		return errors.New("autoSiteRecovery 须声明 1 至 3 个发布页")
	}
	pages := make([]string, 0, len(cfg.PublishPages))
	for _, raw := range cfg.PublishPages {
		if raw == "" || strings.TrimSpace(raw) != raw || strings.ContainsAny(raw, " \t\r\n") {
			return errors.New("autoSiteRecovery 发布页地址无效")
		}
		page, ok := siteHTTPSURL(raw)
		if !ok || !exactSiteHost(manifest.Hosts, page.Host) || strings.ContainsAny(raw, "?#") {
			return errors.New("autoSiteRecovery 发布页须为 hosts 逐一声明的公网 HTTPS 地址，且不含端口、凭据、查询、片段或点路径")
		}
		if page.Path == "/" {
			page.Path = ""
		}
		if !slices.Contains(pages, page.String()) {
			pages = append(pages, page.String())
		}
	}
	cfg.PublishPages = pages
	return nil
}

func exactSiteHost(hosts []string, host string) bool {
	for _, entry := range hosts {
		if strings.EqualFold(strings.TrimSpace(entry), host) {
			return true
		}
	}
	return false
}

func siteHTTPSURL(raw string) (*url.URL, bool) {
	u, err := url.Parse(strings.TrimSpace(raw))
	if err != nil || u.Scheme != "https" || u.User != nil || u.Host != u.Hostname() || !validHealthProbeHost(u.Host) ||
		strings.ContainsAny(u.Path, "\\\x00\r\n%") || strings.Contains(u.Path, "//") {
		return nil, false
	}
	for _, part := range strings.Split(u.Path, "/") {
		if part == "." || part == ".." {
			return nil, false
		}
	}
	host, err := normalizeDynamicHost(u.Host)
	if err != nil {
		return nil, false
	}
	u.Host = host
	return u, true
}

func (cfg *ModuleSiteRecovery) publication(host string) bool {
	for _, page := range cfg.PublishPages {
		u, _ := url.Parse(page)
		if siteSameSite(host, u.Host) {
			return true
		}
	}
	return false
}

func (m *jsModule) sitePolicy() *nativeSiteRecovery {
	if cfg := m.manifest.AutoSiteRecovery; cfg != nil {
		return &nativeSiteRecovery{PublishPages: slices.Clone(cfg.PublishPages), PolicyID: hex.EncodeToString(m.revision[:])}
	}
	return nil
}

func (p *jsProvider) sitePolicy() *nativeSiteRecovery {
	p.recovery.mu.Lock()
	defer p.recovery.mu.Unlock()
	return p.sitePolicyLocked()
}

func (p *jsProvider) sitePolicyLocked() *nativeSiteRecovery {
	info := p.module.sitePolicy()
	if info != nil && !p.recovery.retired {
		access := p.recovery.access
		info.Pinned = access.Pin != ""
		info.Enabled = access.PolicyID == info.PolicyID && !info.Pinned
		if info.Enabled {
			info.ActiveSite = access.Active
		}
	}
	return info
}

func reservedSiteKey(name string) bool {
	return strings.EqualFold(strings.TrimRight(name, " ."), siteGrantState)
}

func siteAccessKey(id string) string { return "site-access-" + id + ".json" }
func legacySiteKey(id string) string { return moduleStatePrefix + id + "-" + siteGrantState }

func readSiteAccess(host Host, id string) (siteAccess, error) {
	data, err := host.LoadState(siteAccessKey(id))
	if err != nil {
		return siteAccess{}, err
	}
	if len(data) == 0 {
		legacy, err := host.LoadState(legacySiteKey(id))
		if err != nil {
			return siteAccess{}, err
		}
		pin, _ := siteOrigin(string(legacy))
		return siteAccess{Pin: pin}, nil
	}
	var access siteAccess
	if json.Unmarshal(data, &access) != nil {
		return siteAccess{}, nil
	}
	if access.Pin != "" {
		pin, _ := siteOrigin(access.Pin)
		return siteAccess{Pin: pin}, nil
	}
	return access, nil
}

func saveSiteAccess(host Host, id string, next siteAccess) error {
	var data []byte
	if d, ok := host.(*Downloader); ok {
		if d.cfg.dataDir == "" {
			return errors.New("应用数据目录无效")
		}
		if err := os.MkdirAll(d.cfg.dataDir, 0700); err != nil {
			return err
		}
	}
	if next != (siteAccess{}) {
		data, _ = json.Marshal(next)
		if err := host.SaveState(siteAccessKey(id), data); err != nil {
			return err
		}
		_ = host.SaveState(legacySiteKey(id), nil)
		return nil
	}
	if err := host.SaveState(legacySiteKey(id), nil); err != nil {
		return err
	}
	return host.SaveState(siteAccessKey(id), nil)
}

func (m *jsModule) acceptsSiteAccess(access siteAccess) bool {
	if !m.manifest.HostRotation {
		return false
	}
	if access.Pin != "" {
		origin, err := siteOrigin(access.Pin)
		return err == nil && origin == access.Pin
	}
	cfg := m.manifest.AutoSiteRecovery
	if cfg == nil || access.PolicyID != hex.EncodeToString(m.revision[:]) {
		return false
	}
	if access.Active == "" {
		return access.Page == 0
	}
	if access.Page < 1 || access.Page > len(cfg.PublishPages) {
		return false
	}
	origin, ok := m.siteCandidate(access.Active, nil)
	return ok && origin == access.Active
}

func (p *jsProvider) loadSiteGrant() {
	if !p.module.manifest.HostRotation {
		return
	}
	access, err := readSiteAccess(p.host, p.module.manifest.ID)
	if err != nil || !p.module.acceptsSiteAccess(access) {
		return
	}
	p.recovery.access = access
	if origin := FirstNonEmpty(access.Pin, access.Active); origin != "" {
		p.grant.Store(&origin)
	}
}

func (s *siteRecoveryState) invalidateLocked() {
	s.epoch++
	s.failures = 0
	s.after = time.Time{}
	s.selecting = false
	if s.flight != nil {
		s.flight.cancel()
		s.flight = nil
	}
}

func (p *jsProvider) publishAccessLocked(next siteAccess) {
	p.recovery.access = next
	p.recovery.failures = 0
	p.site.Store(nil)
	if origin := FirstNonEmpty(next.Pin, next.Active); origin != "" {
		p.grant.Store(&origin)
	} else {
		p.grant.Store(nil)
	}
	p.cacheMu.Lock()
	clear(p.cache)
	p.cacheMu.Unlock()
	if d, ok := p.host.(*Downloader); ok {
		d.RememberSite(p.module.manifest.ID, "")
	}
	if p.module.manifest.BrowserFingerprint {
		browserSiteRevision.Add(1)
	}
}

func (p *jsProvider) persistSiteAccess(ctx context.Context, next siteAccess) error {
	if !p.module.manifest.HostRotation {
		return errors.New("该站源未开启换源授权")
	}
	if p.recovery.retired {
		return errors.New("站源已变更，请重新打开")
	}
	if err := ctx.Err(); err != nil {
		return err
	}
	if err := saveSiteAccess(p.host, p.module.manifest.ID, next); err != nil {
		return errors.New("无法保存站源授权，请检查本机存储")
	}
	return nil
}

func (p *jsProvider) notifySiteChanged() {
	if d, ok := p.host.(*Downloader); ok {
		d.notifySiteChanged(p.module.manifest.ID)
	}
}

func (d *Downloader) notifySiteChanged(id string) {
	if d.siteChanged != nil {
		d.siteChanged(id)
	}
}

func (e *nativeEngine) siteChanged(source string) {
	h := &e.health
	h.mu.Lock()
	h.initLocked(e.directory)
	delete(h.items, source)
	h.saveLocked(e.directory)
	h.mu.Unlock()
	if err := e.forgetModuleCachesLocked(source); err != nil {
		e.downloader.recordDiagnostic(diagnosticEvent{Time: time.Now(), Level: "warning", Event: "module.site_cache", Source: source, Code: "write_failed"})
	}
}

func (p *jsProvider) changeSiteAccess(ctx context.Context, next siteAccess) error {
	return p.changeSiteAccessAt(ctx, next, 0)
}

func (p *jsProvider) changeSiteAccessAt(ctx context.Context, next siteAccess, selection uint64) error {
	s := &p.recovery
	s.mu.Lock()
	if selection != 0 && (!s.selecting || s.epoch != selection) {
		s.mu.Unlock()
		return errors.New("站源授权已变更，请重新确认")
	}
	if !p.module.manifest.HostRotation || s.retired {
		s.mu.Unlock()
		return errors.New("该站源未开启换源授权或已停用")
	}
	if next.PolicyID != "" && s.access.Pin != "" {
		s.mu.Unlock()
		return errors.New("已手动固定站点，请先恢复默认")
	}
	if next.PolicyID != "" && next.PolicyID == s.access.PolicyID {
		s.mu.Unlock()
		return nil
	}
	if err := p.persistSiteAccess(ctx, next); err != nil {
		s.mu.Unlock()
		return err
	}
	changed := p.preferredSite() != FirstNonEmpty(next.Pin, next.Active)
	s.invalidateLocked()
	p.publishAccessLocked(next)
	s.mu.Unlock()
	if changed {
		p.notifySiteChanged()
	}
	return nil
}

func (p *jsProvider) saveSiteGrant(raw string) error {
	origin, err := siteOrigin(raw)
	if err != nil {
		return err
	}
	return p.changeSiteAccess(context.Background(), siteAccess{Pin: origin})
}

func (p *jsProvider) clearSiteGrant() error {
	return p.changeSiteAccess(context.Background(), siteAccess{})
}

func (e *nativeEngine) moduleSiteRecovery(ctx context.Context, input nativeInput) (any, error) {
	if !moduleIDPattern.MatchString(input.Source) || input.URL != "" || input.Message == "" ||
		input.Command != "enable" && input.Command != "disable" {
		return nil, errors.New("自动换址请求无效")
	}
	loadedModules.Lock()
	defer loadedModules.Unlock()
	provider, _ := e.downloader.provider(input.Source)
	p, ok := provider.(*jsProvider)
	if !ok || p.module.manifest.ID != input.Source || p.module.active.Load() != p {
		return nil, errors.New("站源未安装或已停用")
	}
	info := p.sitePolicy()
	if info == nil || info.PolicyID != input.Message {
		return nil, errors.New("站源授权声明已变更，请重新确认")
	}
	if !info.Pinned || input.Command == "enable" {
		var next siteAccess
		if input.Command == "enable" {
			next.PolicyID = info.PolicyID
		}
		if err := p.changeSiteAccess(ctx, next); err != nil {
			return nil, err
		}
	}
	return p.siteStatus(ctx)
}

func (d *Downloader) activeSiteProvider(id string) *jsProvider {
	d.providersMu.Lock()
	defer d.providersMu.Unlock()
	p, _ := d.providers[id].(*jsProvider)
	if p == nil || !p.module.manifest.HostRotation {
		return nil
	}
	return p
}

func (p *jsProvider) retireSiteLocked() {
	p.recovery.invalidateLocked()
	p.recovery.retired = true
	p.recovery.access = siteAccess{}
	p.grant.Store(nil)
	p.site.Store(nil)
}

func (d *Downloader) retireSiteProvider(id string) {
	if p := d.activeSiteProvider(id); p != nil {
		p.recovery.mu.Lock()
		p.retireSiteLocked()
		p.recovery.mu.Unlock()
	}
}

func (d *Downloader) removeSiteAccess(id string) error {
	p := d.activeSiteProvider(id)
	if p != nil {
		p.recovery.mu.Lock()
		defer p.recovery.mu.Unlock()
		p.recovery.invalidateLocked()
	}
	if err := saveSiteAccess(d, id, siteAccess{}); err != nil {
		return errors.New("无法清除站源授权")
	}
	if p != nil {
		p.retireSiteLocked()
	}
	return nil
}

func (d *Downloader) reconcileSitePolicy(m *jsModule) error {
	id := m.manifest.ID
	access, err := readSiteAccess(d, id)
	if err != nil {
		return errors.New("无法读取站源授权")
	}
	if access != (siteAccess{}) && !m.acceptsSiteAccess(access) {
		return saveSiteAccess(d, id, siteAccess{})
	}
	return nil
}

func (d *Downloader) prepareSiteReplacement(id string, manifest, code []byte, exists bool) error {
	access, err := readSiteAccess(d, id)
	if err != nil {
		return errors.New("无法读取站源授权")
	}
	if access.PolicyID != "" {
		revision := siteModuleRevision(manifest, code)
		if !exists || access.PolicyID != hex.EncodeToString(revision[:]) {
			return saveSiteAccess(d, id, siteAccess{})
		}
	}
	return nil
}

func (e *nativeEngine) deleteDataWithSiteAccess() ([]string, error) {
	loadedModules.Lock()
	defer loadedModules.Unlock()
	var paused []*jsProvider
	for id := range loadedModules.ids {
		if p := e.downloader.activeSiteProvider(id); p != nil {
			p.recovery.mu.Lock()
			p.recovery.invalidateLocked()
			p.recovery.selecting = true
			p.recovery.mu.Unlock()
			paused = append(paused, p)
		}
	}
	left, err := e.deleteAllData()
	for _, p := range paused {
		p.recovery.mu.Lock()
		p.recovery.selecting = false
		if err == nil {
			p.retireSiteLocked()
		}
		p.recovery.mu.Unlock()
	}
	return left, err
}
