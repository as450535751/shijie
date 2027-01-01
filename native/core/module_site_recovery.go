package core

import (
	"context"
	"errors"
	"maps"
	"net/url"
	"reflect"
	"strings"
	"time"
)

type siteFlight struct {
	ctx         context.Context
	cancel      context.CancelFunc
	ready       chan struct{}
	next        siteAccess
	waiters     int
	committed   bool
	writeFailed bool
}

func (p *jsProvider) completeSiteCall(ctx context.Context, function string, result any, encoded []byte, a *siteAttempt, original error) error {
	if ctx.Err() != nil {
		return ctx.Err()
	}
	s := &p.recovery
	if original == nil {
		s.mu.Lock()
		if s.epoch == a.epoch && s.access == a.before {
			s.failures = 0
		}
		s.mu.Unlock()
		return nil
	}
	if errors.Is(original, ErrSourceLogin) || errors.Is(original, context.Canceled) {
		return original
	}
	work, cancel := context.WithTimeout(ctx, siteGrantTimeout)
	defer cancel()
	if !a.recoverable(work, p.module) {
		return original
	}
	flight := p.joinSiteFlight(work, a)
	if flight == nil {
		return original
	}
	defer p.leaveSiteFlight(flight)
	stop := context.AfterFunc(flight.ctx, cancel)
	defer stop()
	select {
	case <-work.Done():
		if ctx.Err() != nil {
			return ctx.Err()
		}
		return original
	case <-flight.ready:
	}
	if flight.next.Active == "" || work.Err() != nil || flight.ctx.Err() != nil {
		return original
	}
	if a.failed[siteRedirectHost(strings.TrimPrefix(flight.next.Active, "https://"))] {
		return original
	}
	if a.unsafe {
		p.verifyReadOnlySite(work, a, flight)
		if ctx.Err() != nil {
			return ctx.Err()
		}
		return original
	}
	trial := &siteAttempt{candidate: flight.next.Active, failed: map[string]bool{}}
	temp := reflect.New(reflect.TypeOf(result).Elem())
	err := p.invokeOnce(work, function, temp.Interface(), encoded, trial)
	valid := err == nil && trial.cleanRead() && p.validSiteResult(temp.Interface())
	if valid {
		if !p.commitSiteFlight(work, a, flight) {
			return original
		}
		reflect.ValueOf(result).Elem().Set(temp.Elem())
		return nil
	}
	if function == "search" && err == nil && trial.cleanRead() && validEmptySearch(temp.Interface()) {
		reflect.ValueOf(result).Elem().Set(temp.Elem())
		return nil
	}
	if trial.unsafe && work.Err() == nil {
		p.verifyReadOnlySite(work, a, flight)
		return original
	}
	if ctx.Err() != nil {
		return ctx.Err()
	}
	return original
}

func (p *jsProvider) verifyReadOnlySite(work context.Context, a *siteAttempt, flight *siteFlight) {
	check := &siteAttempt{candidate: flight.next.Active, failed: map[string]bool{}}
	var page jsDramaPage
	if p.invokeOnce(work, "catalogPage", &page, []byte(`[1,""]`), check) == nil && check.cleanRead() && p.validSiteResult(&page) {
		p.commitSiteFlight(work, a, flight)
	}
}

func validEmptySearch(result any) bool {
	page, ok := result.(*jsDramaPage)
	return ok && page.Warning == "" && len(page.Items) == 0
}

func (a *siteAttempt) cleanRead() bool {
	return a.success && !a.blocked && !a.unsafe && len(a.failed) == 0 && strings.TrimSpace(a.body) != ""
}

func (p *jsProvider) validSiteResult(result any) bool {
	id := p.module.manifest.ID
	dramaOK := func(d Drama) bool {
		if d.Source != "" && d.Source != id || strings.TrimSpace(d.Title) == "" && strings.TrimSpace(d.Name) == "" {
			return false
		}
		if d.ID == "" {
			return strings.TrimSpace(d.SourceID) != ""
		}
		key, found := strings.CutPrefix(d.ID, id+":")
		return found && strings.TrimSpace(key) != ""
	}
	switch value := result.(type) {
	case *jsDramaPage:
		if len(value.Items) == 0 || value.Warning != "" {
			return false
		}
		for _, item := range value.Items {
			if !dramaOK(item) {
				return false
			}
		}
		return true
	case *jsDetail:
		if !dramaOK(value.Drama) || len(value.Chapters) == 0 {
			return false
		}
		for _, c := range value.Chapters {
			if !strings.HasPrefix(c.ID, id+":") || c.Source != "" && c.Source != id {
				return false
			}
		}
		return true
	case *jsMedia:
		u, err := url.Parse(value.URL)
		return err == nil && u.User == nil && IsProviderHTTPMediaURL(value.URL) && value.providerMedia().validateTransforms() == nil
	}
	return false
}

func (p *jsProvider) joinSiteFlight(ctx context.Context, a *siteAttempt) *siteFlight {
	s := &p.recovery
	s.mu.Lock()
	defer s.mu.Unlock()
	if ctx.Err() != nil || s.epoch != a.epoch || s.selecting || s.retired || s.access.PolicyID == "" || p.module.active.Load() != p {
		return nil
	}
	if s.access != a.before {
		if s.access.Active == "" {
			return nil
		}
		f := &siteFlight{ctx: ctx, cancel: func() {}, ready: make(chan struct{}), next: s.access, committed: true, waiters: 1}
		close(f.ready)
		return f
	}
	if s.flight != nil {
		s.flight.waiters++
		return s.flight
	}
	if time.Now().Before(s.after) {
		return nil
	}
	cfg := p.module.manifest.AutoSiteRecovery
	s.failures++
	if !a.missing && !a.moved && len(a.failed) < 2 && s.failures < cfg.FailureThreshold {
		return nil
	}
	deadline, _ := ctx.Deadline()
	remaining := time.Until(deadline)
	if remaining <= 0 {
		return nil
	}
	base := withProxySource(context.Background(), p.module.manifest.ID)
	if backgroundRequest(ctx) {
		base = context.WithValue(base, BackgroundCatalogKey{}, true)
	}
	shared, cancel := context.WithTimeout(base, siteGrantTimeout)
	f := &siteFlight{ctx: shared, cancel: cancel, ready: make(chan struct{}), waiters: 1}
	s.flight = f
	excluded := maps.Clone(a.failed)
	for _, site := range []string{a.preferred, a.before.Active, p.module.manifest.BaseURL} {
		if u, err := url.Parse(site); err == nil {
			excluded[siteRedirectHost(u.Host)] = true
		}
	}
	go func() {
		defer close(f.ready)
		probe, stop := context.WithDeadline(shared, deadline.Add(-remaining/4))
		defer stop()
		start := time.Now()
		f.next = p.discoverSite(probe, excluded)
		if probe.Err() != nil {
			f.next = siteAccess{}
		}
		p.recordSiteRecovery("discovery", f.next.Active != "", start)
	}()
	return f
}

func (p *jsProvider) leaveSiteFlight(f *siteFlight) {
	s := &p.recovery
	s.mu.Lock()
	defer s.mu.Unlock()
	f.waiters--
	if f.waiters != 0 {
		return
	}
	f.cancel()
	if s.flight == f {
		s.flight = nil
		s.failures = 0
		if !f.committed {
			select {
			case <-f.ready:
				s.after = time.Now().Add(time.Duration(p.module.manifest.AutoSiteRecovery.CooldownSeconds) * time.Second)
			default:
			}
		}
	}
}

func (p *jsProvider) commitSiteFlight(ctx context.Context, a *siteAttempt, f *siteFlight) bool {
	s := &p.recovery
	start := time.Now()
	s.mu.Lock()
	if ctx.Err() != nil || f.ctx.Err() != nil || s.epoch != a.epoch || s.selecting || s.retired || p.module.active.Load() != p ||
		s.access.PolicyID != f.next.PolicyID || f.writeFailed {
		s.mu.Unlock()
		return false
	}
	if f.committed || s.access == f.next {
		current := s.access == f.next
		s.mu.Unlock()
		return current
	}
	if s.flight != f || s.access != a.before || p.preferredSite() != a.preferred || !p.module.acceptsSiteAccess(f.next) {
		s.mu.Unlock()
		return false
	}
	if err := p.persistSiteAccess(ctx, f.next); err != nil {
		f.writeFailed = true
		s.mu.Unlock()
		return false
	}
	f.committed = true
	s.after = time.Now().Add(5 * time.Second)
	p.publishAccessLocked(f.next)
	s.mu.Unlock()
	p.recordSiteRecovery("commit", true, start)
	p.notifySiteChanged()
	return true
}

func (p *jsProvider) recordSiteRecovery(stage string, success bool, started time.Time) {
	if d, ok := p.host.(*Downloader); ok && d.diagnostics != nil {
		code := "failed"
		if success {
			code = "ok"
		}
		d.recordDiagnostic(diagnosticEvent{Time: time.Now(), Level: "info", Event: "module.site_" + stage,
			Source: p.module.manifest.ID, Code: code, ElapsedMS: time.Since(started).Milliseconds()})
	}
}
