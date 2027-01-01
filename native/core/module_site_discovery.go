package core

import (
	"context"
	"encoding/json"
	"errors"
	"html"
	"net/http"
	"net/url"
	"regexp"
	"strings"
	"sync"
	"time"
)

const siteProbeLimit = 6

var (
	siteLinks          = regexp.MustCompile(`(?i)https?://[^\s<>"'\\` + "`" + `]+`)
	siteResourceName   = regexp.MustCompile(`(?i)^(?:ad[sx]?|advert(?:ising)?|analytics|banner|cdn|click|file|image|img|media|pic|player|poster|resource|static|stats|track(?:er|ing)?|video)\d*(?:[.-]|$)`)
	siteResourcePath   = regexp.MustCompile(`(?i)\.(?:css|js|mjs|png|jpg|jpeg|webp|avif|ico|svg|gif|woff2?|zip|apk|exe|ts|m3u8|mp4|mpd|flv|webm|m4s|m4v|mp3)(?:$|/)`)
	siteSensitivePath  = regexp.MustCompile(`(?i)(?:^|[/.;_-])(?:login|logout|signin|signup|register|captcha|oauth|authorize|password|session|payment|checkout|subscribe|delete|remove|upload|callback)(?:$|[/.;_-])`)
	siteSensitiveParam = regexp.MustCompile(`(?i)(token|secret|passw|auth|cookie|session|sign|ticket|credential|captcha|jwt|bearer|api.?key|^key$|^sig$|^sid$|^pwd$|^csrf|^access|^code$)`)
)

func privateSiteRequest(u *url.URL) bool {
	if u == nil || u.User != nil || u.Fragment != "" || siteSensitivePath.MatchString(u.Path) || siteResourcePath.MatchString(u.Path) {
		return true
	}
	query, err := url.ParseQuery(u.RawQuery)
	if err != nil {
		return true
	}
	for key, values := range query {
		if siteSensitiveParam.MatchString(key) {
			return true
		}
		for _, v := range values {
			if strings.Contains(v, "://") || strings.HasPrefix(v, "//") {
				return true
			}
		}
	}
	return false
}

func (m *jsModule) siteCandidate(raw string, excluded map[string]bool) (string, bool) {
	u, ok := siteHTTPSURL(raw)
	if !ok || strings.ContainsAny(raw, "?#") || u.Path != "" && u.Path != "/" {
		return "", false
	}
	host := siteRedirectHost(u.Host)
	if excluded[host] || m.manifest.AutoSiteRecovery.publication(host) || siteResourceName.MatchString(host) ||
		m.allowsDynamicHost(host) && !m.allowsStaticHost(host) {
		return "", false
	}
	if _, owned := staticOwnerForHost(host, m.manifest.ID); owned {
		return "", false
	}
	if _, owned := staticOwnerForHost("www."+host, m.manifest.ID); owned {
		return "", false
	}
	return "https://" + u.Host, true
}

func publishedSiteOrigins(body string) map[string]bool {
	text := html.UnescapeString(strings.ReplaceAll(body, `\/`, `/`))
	available := map[string]bool{}
	for _, pos := range siteLinks.FindAllStringIndex(text, -1) {
		start, end := pos[0], pos[1]
		if start > 0 && strings.ContainsRune("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_/.:@?&%-", rune(text[start-1])) {
			continue
		}
		prefix := strings.ToLower(strings.TrimSpace(text[max(0, start-96):start]))
		if strings.HasSuffix(strings.TrimRight(prefix, "\"' "), "src=") || strings.HasSuffix(prefix, "url(") {
			continue
		}
		raw := strings.TrimRight(text[start:end], ",;！。，；）)]}")
		u, ok := siteHTTPSURL(raw)
		if !ok || privateSiteRequest(u) || strings.Contains(raw, "#") {
			continue
		}
		available["https://"+u.Host] = true
	}
	return available
}

func restrictedSiteRedirect(next *http.Request, via []*http.Request) error {
	u, ok := siteHTTPSURL(next.URL.String())
	if !ok || privateSiteRequest(u) {
		return errors.New("站点接口重定向地址异常")
	}
	next.Header.Set("Referer", "https://"+u.Host+"/")
	return nil
}

func (p *jsProvider) readPublicSite(ctx context.Context, raw string, timeout time.Duration, limit int64, follow bool) (HTTPResponse, error) {
	u, ok := siteHTTPSURL(raw)
	if !ok || privateSiteRequest(u) {
		return HTTPResponse{}, errors.New("站点只允许公开页面读取")
	}
	if limit <= 0 || limit > siteGrantBodyLimit {
		limit = siteGrantBodyLimit
	}
	if timeout <= 0 || timeout > siteGrantTimeout {
		timeout = siteGrantTimeout
	}
	ctx, cancel := context.WithTimeout(ctx, timeout)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, raw, nil)
	if err != nil {
		return HTTPResponse{}, errors.New("站点请求地址无效")
	}
	d, _ := p.host.(*Downloader)
	if d != nil && d.limiter != nil {
		release, _, err := d.waitForRequest(req, "catalog")
		if err != nil {
			return HTTPResponse{}, err
		}
		defer release()
	}
	response, _, err := siteGrantRequest(ctx, p.siteGrantClient(), HTTPRequest{
		URL: raw, Limit: limit, FollowRedirects: follow, AnyStatus: true, ValidateRedirect: restrictedSiteRedirect,
		Header: map[string]string{"Referer": "https://" + u.Host + "/", "Accept": siteGrantAccept},
	})
	if err != nil {
		return response, err
	}
	httpResponse := &http.Response{StatusCode: response.Status, Header: http.Header(response.Header), Request: req}
	if d != nil && d.limiter != nil {
		d.limiter.observe(req, httpResponse)
	}
	if response.Blocked || retryAfter(httpResponse.Header, time.Now()) > 0 {
		return response, inspectSourceResponse(httpResponse, response.Body)
	}
	return response, nil
}

func (p *jsProvider) verifiedSite(ctx context.Context, origin string) bool {
	response, err := p.readPublicSite(ctx, origin+"/", siteGrantTimeout, siteGrantBodyLimit, true)
	if err != nil || !siteGrantStatusOK(response.Status) || len(response.Body) == 0 {
		return false
	}
	raw, err := p.module.siteEval(ctx, "siteVerify", response.URL, string(response.Body))
	return err == nil && string(raw) == "true"
}

func (p *jsProvider) probeSiteCandidates(ctx context.Context, origins []string) string {
	if len(origins) == 0 {
		return ""
	}
	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	n := min(len(origins), p.module.manifest.AutoSiteRecovery.ProbeConcurrency)
	queue := make(chan int, len(origins))
	results := make([]chan bool, len(origins))
	for i := range origins {
		results[i] = make(chan bool, 1)
		queue <- i
	}
	close(queue)
	var wg sync.WaitGroup
	for range n {
		wg.Go(func() {
			for i := range queue {
				if ctx.Err() != nil {
					return
				}
				results[i] <- p.verifiedSite(ctx, origins[i])
			}
		})
	}
	var first string
	for i, answer := range results {
		select {
		case ok := <-answer:
			if ok {
				first = origins[i]
			}
		case <-ctx.Done():
		}
		if first != "" || ctx.Err() != nil {
			break
		}
	}
	cancel()
	wg.Wait()
	return first
}

func (p *jsProvider) discoverSite(ctx context.Context, excluded map[string]bool) siteAccess {
	cfg := p.module.manifest.AutoSiteRecovery
	seen := map[string]bool{}
	for index, page := range cfg.PublishPages {
		if len(seen) >= siteProbeLimit || ctx.Err() != nil {
			break
		}
		response, err := p.readPublicSite(ctx, page, siteGrantTimeout, siteGrantBodyLimit, true)
		if err != nil || !siteGrantStatusOK(response.Status) || len(response.Body) == 0 {
			continue
		}
		body := string(response.Body)
		raw, err := p.module.siteEval(ctx, "siteCandidates", response.URL, body)
		var candidates []string
		if err != nil || len(raw) > siteGrantBodyLimit || json.Unmarshal(raw, &candidates) != nil {
			continue
		}
		published := publishedSiteOrigins(body)
		var origins []string
		for _, candidate := range candidates {
			origin, ok := p.module.siteCandidate(candidate, excluded)
			if !ok || !published[origin] {
				continue
			}
			key := siteRedirectHost(strings.TrimPrefix(origin, "https://"))
			if seen[key] {
				continue
			}
			seen[key] = true
			origins = append(origins, origin)
			if len(seen) == siteProbeLimit {
				break
			}
		}
		if origin := p.probeSiteCandidates(ctx, origins); origin != "" {
			return siteAccess{PolicyID: p.module.sitePolicy().PolicyID, Active: origin, Page: index + 1}
		}
	}
	return siteAccess{}
}
