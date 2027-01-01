package core

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"strings"
	"time"
)

type ProviderMedia struct {
	MediaTransform MediaTransform `json:",omitzero"`
	Credentials    *MediaCredentials
	URL            string
	Referer        string
	Duration       time.Duration
	Playlist       string
	HLSKey         []byte
	CENCKey        []byte
	Quality        int
	Variants       []ProviderMedia
}

func (d *Downloader) providerBaseURL(source string) string {
	source = canonicalProviderSource(source)
	if descriptor, ok := registeredDescriptor(source); ok {
		if p, ok := d.provider(source); ok {
			if sited, ok := p.(Sited); ok {
				return strings.TrimRight(sited.BaseURL(), "/")
			}
		}
		return strings.TrimRight(descriptor.BaseURL, "/")
	}
	return "https://d2pypzndaqisk.cloudfront.net"
}

func ProviderSourceForURL(raw string) string {
	parsed, err := url.Parse(raw)
	if err != nil {
		return ""
	}
	host := strings.ToLower(parsed.Hostname())
	if id, ok := registeredSource(host); ok {
		return id
	}
	return ""
}

func (d *Downloader) providerURLCandidates(ctx context.Context, raw string) []string {
	source := ProviderSourceForURL(raw)
	if descriptor, registered := registeredDescriptor(source); source == "" || registered && descriptor.NoHostRotation {
		return []string{raw}
	}
	parsed, _ := url.Parse(raw)
	d.providerMu.Lock()
	preferred := d.providerHosts[source]
	d.providerMu.Unlock()
	var candidates []string
	seen := map[string]bool{}
	add := func(candidate string) {
		if candidate != "" && !seen[candidate] {
			seen[candidate] = true
			candidates = append(candidates, candidate)
		}
	}
	add(RehostProviderURL(parsed, preferred))
	configured := d.providerBaseURL(source)
	add(RehostProviderURL(parsed, configured))
	if ProviderSourceForURL(configured) == "" {
		return candidates
	}
	rotated := []string{raw}
	if mirrors, ok := ctx.Value(providerTextMirrorsKey{}).([]string); ok {
		rotated = mirrors
	} else if p, ok := d.provider(source); ok {
		if rotator, ok := providerAs[URLRotator](p); ok {
			rotated = rotator.URLCandidates(raw)
		}
	}
	for _, candidate := range rotated {
		add(candidate)
	}
	return candidates
}

func (d *Downloader) resolveProviderMedia(ctx context.Context, task Task) (ProviderMedia, error) {
	chapter := task.Chapter
	chapter.Source = canonicalProviderSource(chapter.Source)
	if chapter.Source == "" {
		chapter.Source = SourceFromDramaID(task.DramaID)
	}
	p, ok := d.provider(chapter.Source)
	if !ok {
		return ProviderMedia{}, fmt.Errorf("unsupported provider source: %s", chapter.Source)
	}
	return p.ResolveMedia(ctx, task)
}

func (d *Downloader) finishProviderMedia(ctx context.Context, media ProviderMedia, source string) (ProviderMedia, error) {
	if !IsProviderHTTPMediaURL(media.URL) {
		return ProviderMedia{}, fmt.Errorf("%s 未返回有效播放地址，请刷新章节或确认站点访问权限", source)
	}
	return d.prepareWebProviderMedia(ctx, media, source)
}

func waitProviderRetry(ctx context.Context, attempt int) error {
	delay := 150 * time.Millisecond << min(attempt-2, 3)
	if deadline, ok := ctx.Deadline(); ok {
		remaining := time.Until(deadline)
		if remaining <= 0 {
			return context.DeadlineExceeded
		}
		delay = min(delay, remaining/4)
	}
	timer := time.NewTimer(delay)
	defer timer.Stop()
	select {
	case <-timer.C:
	case <-ctx.Done():
	}
	return ctx.Err()
}

func (d *Downloader) fetchProviderRequest(ctx context.Context, rawURL, referer string, payload []byte) (string, error) {
	budget := ProviderTimeout
	if backgroundRequest(ctx) {
		budget = min(budget, 8*time.Second)
	}
	ctx, cancel := context.WithTimeout(ctx, budget)
	defer cancel()
	trace, _ := ctx.Value(moduleFetchTraceKey{}).(moduleFetchTrace)
	retries := d.cfg.Retries
	if retries <= 0 {
		retries = 3
	}
	if referer == "" {
		referer = rawURL
	}
	candidates := d.providerURLCandidates(ctx, rawURL)
	if payload != nil {
		candidates, retries = []string{rawURL}, 1
	}
	if session := moduleSessionFromContext(ctx); session != nil {
		allowed := make([]string, 0, len(candidates)+1)
		for _, candidate := range candidates {
			if session.allows(candidate) == nil {
				allowed = append(allowed, candidate)
			}
		}
		if len(allowed) == 0 {
			allowed = append(allowed, rawURL)
		}
		candidates = allowed
	}
	var lastErr error
	tried := 0
	for _, candidate := range candidates {
		if err := ctx.Err(); err != nil {
			return "", err
		}
		attempts := retries
		if len(candidates) > 1 {
			attempts = 1
		}
		for attempt := 1; attempt <= attempts; attempt++ {
			if attempt > 1 {
				if err := waitProviderRetry(ctx, attempt); err != nil {
					return "", err
				}
			}
			tried++
			timeout := budget
			if len(candidates) > 1 {
				timeout = 5 * time.Second
			}
			method, requestBody := http.MethodGet, io.Reader(nil)
			if payload != nil {
				method, requestBody = http.MethodPost, bytes.NewReader(payload)
			}
			req, err := http.NewRequestWithContext(ctx, method, candidate, requestBody)
			if err != nil {
				return "", err
			}
			if payload != nil {
				req.Header.Set("Content-Type", "application/json")
				req.Header.Set("Accept", "application/json")
			}

			req.Header.Set("User-Agent", UserAgent)
			if agent, ok := ctx.Value(providerTextUserAgentKey{}).(string); ok && agent != "" {
				req.Header.Set("User-Agent", agent)
			}
			if ProviderSourceForURL(rawURL) != "" {
				req.Header.Set("Referer", providerRefererForURL(candidate, referer))
			} else {
				req.Header.Set("Referer", referer)
			}
			req.Header.Set("Accept-Language", "zh-CN,zh;q=0.9")
			if cookie, ok := ctx.Value(providerTextCookieKey{}).(string); ok && cookie != "" && nativeSameOriginURLs(rawURL, candidate) {
				req.Header.Set("Cookie", cookie)
			}
			if noCache, _ := ctx.Value(providerTextNoCacheKey{}).(bool); noCache {
				req.Header.Set("Cache-Control", "no-cache")
			}
			started := time.Now()
			resp, err := d.doCatalogRequestWithTimeout(req, timeout)
			if err != nil {
				if trace != nil {
					trace(method, candidate, started, HTTPResponse{}, err)
				}
				if cause := ctx.Err(); cause != nil {
					return "", cause
				}
				lastErr = err
				var backoff *RequestBackoff
				if errors.As(err, &backoff) {
					if backoff.code == sourceRateLimitCode || backoff.code == sourceChallengeCode || backoff.code == sourceServerCode {
						return "", err
					}
					break
				}
				if errors.Is(err, context.Canceled) || errors.Is(err, errNetworkChanged) {
					return "", err
				}
				if sourceErrorCode(err) == "source_tls_certificate" {
					break
				}
				continue
			}
			body, readErr := io.ReadAll(io.LimitReader(resp.Body, ProviderMaxBodyBytes+1))
			closeErr := resp.Body.Close()
			oversized := len(body) > ProviderMaxBodyBytes
			blocked := catalogResponseBlockReason(resp, body) != ""
			var failure error
			switch {
			case readErr != nil || closeErr != nil:
				failure = sourceNetworkError{code: "source_body_read", message: "读取 HTTP 响应体失败", cause: errors.Join(readErr, closeErr)}
			case oversized:
				failure = fmt.Errorf("response exceeds %d bytes", ProviderMaxBodyBytes)
			case resp.StatusCode < 200 || resp.StatusCode >= 300 || blocked:
				failure = d.catalogResponseError(req, resp, body)
			}
			if trace != nil {
				trace(method, candidate, started, HTTPResponse{
					Status: resp.StatusCode, Header: resp.Header, Protocol: resp.Proto,
					Blocked: blocked, Oversized: oversized,
				}, failure)
			}
			if failure != nil {
				lastErr = failure
				var backoff *RequestBackoff
				if sourceErrorCode(failure) == sourceChallengeCode || sourceErrorCode(failure) == sourceRateLimitCode ||
					errors.As(failure, &backoff) && backoff.code == sourceServerCode || retryAfter(resp.Header, time.Now()) > 0 {
					return "", failure
				}
				if oversized || blocked || resp.StatusCode >= 300 && resp.StatusCode < 500 && resp.StatusCode != http.StatusRequestTimeout {
					break
				}
				continue
			}
			if source := ProviderSourceForURL(rawURL); source != "" {
				effectiveURL := req.URL
				if resp.Request != nil {
					effectiveURL = resp.Request.URL
				}
				d.RememberSite(source, effectiveURL.Scheme+"://"+effectiveURL.Host)
			}
			rememberPlaybackResponseURL(ctx, rawURL, resp)
			return string(body), nil
		}

	}
	if len(candidates) > 1 && lastErr != nil {
		name := "站源"
		if descriptor, ok := registeredDescriptor(ProviderSourceForURL(rawURL)); ok && descriptor.Name != "" {
			name = descriptor.Name
		}
		return "", fmt.Errorf("%s请求失败：已尝试 %d 个域名，最后错误：%w", name, tried, lastErr)
	}
	return "", lastErr
}

func RehostProviderURL(u *url.URL, mirror string) string {
	mu, err := url.Parse(mirror)
	if err != nil || mu.Host == "" {
		return ""
	}
	copyURL := *u
	copyURL.Scheme = mu.Scheme
	copyURL.Host = mu.Host
	return copyURL.String()
}

func providerRefererForURL(candidate, fallback string) string {
	target, err := url.Parse(candidate)
	previous, previousErr := url.Parse(fallback)
	if err != nil || target.Host == "" || previousErr != nil || previous.Host == "" {
		return fallback
	}
	if source := ProviderSourceForURL(fallback); source != "" && (source == ProviderSourceForURL(candidate) || ProviderSourceForURL(candidate) == "") {
		previous.Scheme, previous.Host = target.Scheme, target.Host
	}
	previous.Fragment = ""
	return previous.String()
}

func (d *Downloader) GetHuangguoChapters(ctx context.Context, source, sourceID string) (string, []Chapter, error) {
	p, ok := d.provider(source)
	if !ok {
		return "", nil, fmt.Errorf("unsupported provider source: %s", source)
	}
	drama, chapters, err := p.Detail(ctx, sourceID)
	return drama.DisplayTitle(), chapters, err
}

func (d *Downloader) repairCover(drama LibraryDrama) string {
	if d == nil {
		return drama.Cover
	}
	for _, source := range []string{drama.Source, SourceFromDramaID(drama.ID)} {
		if p, ok := d.provider(source); ok {
			if repairer, ok := providerAs[CoverRepairer](p); ok {
				return repairer.RepairCover(drama)
			}
		}
	}
	return drama.Cover
}

func (d *Downloader) mediaAuthorizer(address *url.URL) MediaAuthorizer {
	for _, descriptor := range registeredDescriptors() {
		if p, ok := d.provider(descriptor.ID); ok {
			if authorizer, ok := providerAs[MediaAuthorizer](p); ok && authorizer.AuthorizesMedia(address) {
				return authorizer
			}
		}
	}
	return nil
}
