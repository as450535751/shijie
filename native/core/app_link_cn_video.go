package core

import (
	"context"
	"errors"
	"net/http"
	"net/url"
	"regexp"
	"strings"
)

var (
	cnVideoMediaKeyPattern = regexp.MustCompile(`(?i)"(?:m3u8_url|m3u8url|m3u8|main_url|mainurl|play_url|playurl|video_url|videourl|mp4_url|mp4url)"\s*:\s*"((?:[^"\\]|\\.){4,})"`)
	cnVideoKeyPattern      = regexp.MustCompile(`(?i)"(?:url|src)"\s*:\s*"((?:[^"\\]|\\.){4,})"`)
	cnVideoUnescape        = strings.NewReplacer(
		`\/`, "/",
		`\u002F`, "/",
		`\u002f`, "/",
		`\u003A`, ":",
		`\u003a`, ":",
		`\u0026`, "&",
		`\u003D`, "=",
		`\u003d`, "=",
		`\u003F`, "?",
		`\u003f`, "?",
	)
)

func linkIsCNVideoHost(host string) bool {
	return linkHostMatches(
		host,
		"iqiyi.com",
		"youku.com",
		"tudou.com",
		"mgtv.com",
		"sohu.com",
		"1905.com",
		"1905.tv",
		"fun.tv",
		"toutiao.com",
		"ixigua.com",
		"le.com",
		"letv.com",
		"v.baidu.com",
		"haokan.baidu.com",
	)
}

func cnVideoMediaReference(value string) string {
	reference := strings.TrimSpace(cnVideoUnescape.Replace(value))
	reference = strings.Trim(reference, `"'\\`)
	if reference == "" {
		return ""
	}
	if strings.HasPrefix(reference, "//") {
		reference = "https:" + reference
	}
	lower := strings.ToLower(reference)
	if !strings.HasPrefix(lower, "http") {
		return ""
	}
	if !strings.Contains(lower, ".m3u8") &&
		!strings.Contains(lower, ".mp4") &&
		!strings.Contains(lower, ".flv") {
		return ""
	}
	return reference
}

func resolveCNVideoLink(ctx context.Context, client *http.Client, address string) ([]nativeLinkCandidate, error) {
	probe, err := fetchLinkProbeUA(
		ctx,
		client,
		address,
		"",
		nativeLinkUserAgent,
		nativeLinkPageLimit,
	)
	if err != nil {
		mobile, mobileErr := fetchLinkProbeUA(
			ctx,
			client,
			address,
			"",
			linkMobileUserAgent,
			nativeLinkPageLimit,
		)
		if mobileErr != nil {
			return nil, err
		}
		probe = mobile
	}
	candidates := cnVideoExtract(ctx, client, probe)
	if len(candidates) == 0 {
		mobile, mobileErr := fetchLinkProbeUA(
			ctx,
			client,
			address,
			"",
			linkMobileUserAgent,
			nativeLinkPageLimit,
		)
		if mobileErr == nil {
			candidates = cnVideoExtract(ctx, client, mobile)
		}
	}
	if len(candidates) == 0 {
		return nil, errors.New("该站点需要登录或开通会员，暂时无法直接解析播放地址")
	}
	return candidates, nil
}

func cnVideoExtract(
	ctx context.Context,
	client *http.Client,
	probe *nativeLinkProbe,
) []nativeLinkCandidate {
	page := parseLinkPage(probe.Body)
	title := strings.TrimSpace(page.title)
	if title == "" {
		title = linkHostOf(probe.FinalURL)
	}
	if kind := linkBodyKind(probe); kind == "file" || kind == "hls" {
		candidate, ok := linkCandidateFromProbe(ctx, client, probe, "", title)
		if ok {
			return []nativeLinkCandidate{candidate}
		}
	}
	body := string(probe.Body)
	references := make([]string, 0, 8)
	seen := map[string]bool{}
	add := func(value string) {
		reference := cnVideoMediaReference(value)
		if reference == "" || seen[reference] {
			return
		}
		seen[reference] = true
		references = append(references, reference)
	}
	for _, match := range cnVideoMediaKeyPattern.FindAllStringSubmatch(body, -1) {
		if len(match) > 1 {
			add(match[1])
		}
	}
	for _, match := range cnVideoKeyPattern.FindAllStringSubmatch(body, -1) {
		if len(match) > 1 {
			add(match[1])
		}
	}
	for _, match := range nativeLinkMediaURLPattern.FindAllString(
		cnVideoUnescape.Replace(body),
		-1,
	) {
		add(match)
	}
	origin := "https://" + linkHostOf(probe.FinalURL) + "/"
	candidates := make([]nativeLinkCandidate, 0, 3)
	for _, reference := range references {
		if len(candidates) >= nativeLinkMaxCandidates {
			break
		}
		if err := ctx.Err(); err != nil {
			return nil
		}
		resolved := reference
		if relative, err := url.Parse(reference); err == nil && !relative.IsAbs() {
			resolved = linkResolveReference(probe.FinalURL, reference)
		}
		if resolved == "" {
			continue
		}
		media, err := fetchLinkProbe(ctx, client, resolved, origin, nativeLinkProbeBytes)
		if err != nil {
			continue
		}
		candidate, ok := linkCandidateFromProbe(
			ctx,
			client,
			media,
			origin,
			title,
		)
		if !ok {
			continue
		}
		if candidate.Page == "" {
			candidate.Page = probe.FinalURL
		}
		candidates = append(candidates, candidate)
	}
	return candidates
}
