package core

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"net/url"
	"path"
	"regexp"
	"strings"
)

var (
	linkCCTVVideoID   = regexp.MustCompile(`(?i)^[a-f0-9]{32}$`)
	linkCCTVWatchPath = regexp.MustCompile(`(?i)^/\d{4}/\d{2}/\d{2}/VIDE[0-9a-z]+\.shtml$`)
	linkCCTVPageVideo = regexp.MustCompile(`(?i)(?:\b(?:guid|videoCenterId)["']?\s*[:=]\s*|["']videoCenterId["']\s*,\s*)["']([a-f0-9]{32})["']`)
	linkTEDTalkPath   = regexp.MustCompile(`^/talks/[0-9A-Za-z_-]+/?$`)
)

func resolvePublicVideoLinkSite(ctx context.Context, client *http.Client, address string) ([]nativeLinkCandidate, bool, error) {
	page, err := url.Parse(address)
	if err != nil {
		return nil, false, nil
	}
	switch strings.ToLower(page.Hostname()) {
	case "tv.cctv.com", "tv.cctv.cn", "tv.cntv.cn":
		id := linkCCTVVideoIDFromURL(page)
		if id == "" && !linkCCTVWatchPath.MatchString(page.Path) {
			return nil, false, nil
		}
		candidates, err := resolveCCTVVideoLink(ctx, client, address, id)
		return candidates, true, err
	case "news.cgtn.com":
		if strings.HasPrefix(page.Path, "/news/") && strings.HasSuffix(page.Path, "/p.html") {
			return resolveDeclaredVideoPage(ctx, client, address, "CGTN")
		}
	case "ted.com", "www.ted.com", "embed.ted.com":
		if linkTEDTalkPath.MatchString(page.Path) {
			page.Scheme = "https"
			page.Host = "www.ted.com"
			page.User = nil
			return resolveDeclaredVideoPage(ctx, client, page.String(), "TED")
		}
	}
	return nil, false, nil
}

func linkCCTVVideoIDFromURL(page *url.URL) string {
	query := page.Query()
	for _, id := range []string{query.Get("pid"), query.Get("guid")} {
		if linkCCTVVideoID.MatchString(id) {
			return id
		}
	}
	if id := path.Base(page.Path); strings.HasPrefix(page.Path, "/video/") && linkCCTVVideoID.MatchString(id) {
		return id
	}
	return ""
}

func resolveCCTVVideoLink(ctx context.Context, client *http.Client, address, id string) ([]nativeLinkCandidate, error) {
	pageURL := address
	title := "央视网视频"
	if id == "" {
		page, err := fetchLinkProbe(ctx, client, address, "", nativeLinkPageLimit)
		if err != nil {
			return nil, err
		}
		match := linkCCTVPageVideo.FindSubmatch(page.Body)
		if len(match) != 2 {
			return nil, errors.New("没有找到央视网视频标识，请粘贴单集点播页链接")
		}
		id = string(match[1])
		pageURL = page.FinalURL
		if pageTitle := parseLinkPage(page.Body).title; pageTitle != "" {
			title = pageTitle
		}
	}
	query := url.Values{"pid": {id}}
	data, err := linkFetchJSON(ctx, client, "https://vdn.apps.cntv.cn/api/getHttpVideoInfo.do?"+query.Encode(), pageURL, nativeLinkUserAgent)
	if err != nil {
		return nil, err
	}
	mediaURL := linkResolveReference(pageURL, linkText(data["hls_url"], ""))
	if linkMediaExtension(mediaURL) == ".m3u8" {
		if candidate, ok := probeDeclaredVideo(ctx, client, pageURL, mediaURL, linkText(data["title"], title)); ok {
			return []nativeLinkCandidate{candidate}, nil
		}
	}
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	return nil, errors.New("央视网未提供可用的公开点播地址")
}

func resolveDeclaredVideoPage(ctx context.Context, client *http.Client, address, site string) ([]nativeLinkCandidate, bool, error) {
	probe, err := fetchLinkProbe(ctx, client, address, "", nativeLinkPageLimit)
	if err != nil {
		return nil, true, err
	}
	page := parseLinkPage(probe.Body)
	declared := newNativeLinkPage()
	for _, script := range page.scripts {
		if !strings.Contains(script.kind, "ld+json") {
			continue
		}
		var payload any
		if json.Unmarshal(script.text, &payload) == nil {
			declared.addJSONLD(payload, probe.FinalURL)
		}
	}
	title := page.title
	if title == "" {
		title = site + " 视频"
	}
	candidates := make([]nativeLinkCandidate, 0, len(declared.ordered))
	seen := make(map[string]bool)
	for _, mediaURL := range declared.ordered {
		if ctx.Err() != nil || len(candidates) >= nativeLinkMaxCandidates {
			break
		}
		if candidate, ok := probeDeclaredVideo(ctx, client, probe.FinalURL, mediaURL, title); ok && !seen[candidate.URL] {
			seen[candidate.URL] = true
			candidates = append(candidates, candidate)
		}
	}
	if len(candidates) == 0 {
		err := ctx.Err()
		return nil, err != nil, err
	}
	return candidates, true, nil
}

func probeDeclaredVideo(ctx context.Context, client *http.Client, pageURL, mediaURL, title string) (nativeLinkCandidate, bool) {
	var expectedKind string
	switch linkMediaExtension(mediaURL) {
	case ".mp4":
		expectedKind = "file"
	case ".m3u8":
		expectedKind = "hls"
	default:
		return nativeLinkCandidate{}, false
	}
	probe, err := fetchLinkProbe(ctx, client, mediaURL, pageURL, nativeLinkProbeBytes)
	if err != nil || linkBodyKind(probe) != expectedKind {
		return nativeLinkCandidate{}, false
	}
	if expectedKind == "file" && strings.HasPrefix(probe.ContentType, "audio/") {
		return nativeLinkCandidate{}, false
	}
	return linkCandidateFromProbe(ctx, client, probe, pageURL, title)
}
