package core

import (
	"context"
	"errors"
	"net/http"
	"net/url"
	"regexp"
	"strings"
)

// 苹果 CMS（maccms）站点在源模块里占了大半：详情/播放页是 HTML，
// 但站点同时提供 /api.php/provide/vod/?ac=detail&ids=<id> 的 JSON 接口，
// vod_play_url 用 $$$ 分线路、# 分集、每集是「名称$地址」。
// 页面里抠不到播放地址时（详情页、接口站、线路加密）就退回这个接口。
var (
	linkMaccmsIDPatterns = []*regexp.Regexp{
		regexp.MustCompile(`(?i)/vod/(?:detail|play)/id/(\d+)`),
		regexp.MustCompile(`(?i)/v/(\d+)\.html`),
		regexp.MustCompile(`(?i)/detail/(\d+)`),
		regexp.MustCompile(`(?i)/play/(\d+)-\d+-\d+`),
		regexp.MustCompile(`(?i)/content/(\d+)`),
	}
	linkMaccmsMediaPattern = regexp.MustCompile(`(?i)\.(?:m3u8|mp4|flv|webm|mkv|mov|ts)(?:\?|#|$)`)
)

func linkMaccmsID(address string) string {
	parsed, err := url.Parse(address)
	if err != nil {
		return ""
	}
	target := parsed.Path + parsed.Fragment
	for _, pattern := range linkMaccmsIDPatterns {
		if match := pattern.FindStringSubmatch(target); len(match) > 1 {
			return match[1]
		}
	}
	if value := strings.TrimSpace(parsed.Query().Get("id")); linkDigitsPattern.MatchString(value) {
		return value
	}
	return ""
}

type linkMaccmsEpisode struct {
	name string
	url  string
}

func linkMaccmsEpisodes(playURL string) []linkMaccmsEpisode {
	episodes := make([]linkMaccmsEpisode, 0, 8)
	seen := map[string]bool{}
	for _, line := range strings.Split(playURL, "$$$") {
		for _, raw := range strings.Split(line, "#") {
			entry := strings.TrimSpace(raw)
			if entry == "" {
				continue
			}
			name, address := "", entry
			if index := strings.Index(entry, "$"); index >= 0 {
				name, address = strings.TrimSpace(entry[:index]), strings.TrimSpace(entry[index+1:])
			}
			if address == "" || seen[address] || !linkMaccmsMediaPattern.MatchString(address) {
				continue
			}
			seen[address] = true
			episodes = append(episodes, linkMaccmsEpisode{name: name, url: address})
		}
	}
	return episodes
}

func resolveMaccmsAPI(ctx context.Context, client *http.Client, address, pageTitle string) ([]nativeLinkCandidate, error) {
	id := linkMaccmsID(address)
	if id == "" {
		return nil, errors.New("不是苹果 CMS 链接")
	}
	parsed, err := url.Parse(address)
	if err != nil || parsed.Host == "" {
		return nil, errors.New("链接地址无效")
	}
	apiURL := parsed.Scheme + "://" + parsed.Host + "/api.php/provide/vod/?ac=detail&ids=" + url.QueryEscape(id)
	payload, err := linkFetchJSON(ctx, client, apiURL, address, nativeLinkUserAgent)
	if err != nil {
		return nil, err
	}
	rows, _ := payload["list"].([]any)
	if len(rows) == 0 {
		return nil, errors.New("苹果 CMS 接口没有返回剧集")
	}
	item, _ := rows[0].(map[string]any)
	vodName := linkText(item["vod_name"], pageTitle)
	episodes := linkMaccmsEpisodes(linkText(item["vod_play_url"], ""))
	if len(episodes) == 0 {
		return nil, errors.New("苹果 CMS 接口没有可用的播放地址")
	}
	candidates := make([]nativeLinkCandidate, 0, len(episodes))
	for _, episode := range episodes {
		if len(candidates) >= nativeLinkMaxCandidates {
			break
		}
		title := vodName
		if episode.name != "" {
			title = strings.TrimSpace(vodName + " " + episode.name)
		}
		ext := "m3u8"
		if strings.Contains(strings.ToLower(episode.url), ".mp4") {
			ext = "mp4"
		}
		candidates = append(candidates, linkDirectCandidate(ctx, client, episode.url, address, title, ext, address))
	}
	return candidates, nil
}
