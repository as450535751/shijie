package core

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"html"
	"io"
	"net/http"
	"net/url"
	"path"
	"regexp"
	"strconv"
	"strings"
	"time"
)

const (
	linkNeteaseReferer = "https://music.163.com/"
	linkQQReferer      = "https://y.qq.com/"
	linkKuwoReferer    = "https://m.kuwo.cn/"
	linkKugouReferer   = "https://m.kugou.com/"
)

var (
	linkQQMidPattern  = regexp.MustCompile(`^[0-9A-Za-z]{14}$`)
	linkQQPathPattern = regexp.MustCompile(`(?i)/(?:songDetail|songdetail)/([0-9A-Za-z]{14})`)
	linkKugouHash     = regexp.MustCompile(`^[0-9a-f]{32}$`)
	linkKugouFragHash = regexp.MustCompile(`(?i)(?:^|[?&])hash=([0-9a-f]{32})`)
	linkHTMLTitle     = regexp.MustCompile(`(?is)<title[^>]*>(.*?)</title>`)
	linkKuwoPathRID   = regexp.MustCompile(`/play_detail/(\d{3,})`)
)

func linkPostJSON(ctx context.Context, client *http.Client, address, referer, origin, userAgent string, body []byte) (map[string]any, error) {
	request, err := http.NewRequestWithContext(ctx, http.MethodPost, address, bytes.NewReader(body))
	if err != nil {
		return nil, errors.New("解析接口地址无效")
	}
	request.Header.Set("User-Agent", userAgent)
	request.Header.Set("Referer", referer)
	request.Header.Set("Origin", origin)
	request.Header.Set("Content-Type", "application/json")
	request.Header.Set("Accept", "application/json, text/plain, */*")
	response, err := client.Do(request)
	if err != nil {
		return nil, fmt.Errorf("解析链接失败：%w", PublicError(err))
	}
	defer response.Body.Close()
	if response.StatusCode >= 400 {
		return nil, fmt.Errorf("解析链接失败：HTTP %d", response.StatusCode)
	}
	data, err := io.ReadAll(io.LimitReader(response.Body, 2<<20))
	if err != nil {
		return nil, errors.New("解析链接失败：读取响应出错")
	}
	var payload map[string]any
	if json.Unmarshal(data, &payload) != nil {
		return nil, errors.New("解析链接失败：返回内容无法解析")
	}
	return payload, nil
}

func linkFetchText(ctx context.Context, client *http.Client, address, referer, userAgent string, limit int) (string, error) {
	request, err := http.NewRequestWithContext(ctx, http.MethodGet, address, nil)
	if err != nil {
		return "", errors.New("解析接口地址无效")
	}
	request.Header.Set("User-Agent", userAgent)
	if referer != "" {
		request.Header.Set("Referer", referer)
	}
	response, err := client.Do(request)
	if err != nil {
		return "", fmt.Errorf("解析链接失败：%w", PublicError(err))
	}
	defer response.Body.Close()
	if response.StatusCode >= 400 {
		return "", fmt.Errorf("解析链接失败：HTTP %d", response.StatusCode)
	}
	data, err := io.ReadAll(io.LimitReader(response.Body, int64(limit)+1))
	if err != nil {
		return "", errors.New("解析链接失败：读取响应出错")
	}
	if len(data) > limit {
		return "", errors.New("链接内容过大，无法解析")
	}
	return string(data), nil
}

func linkMusicTitle(name, artist string) string {
	name, artist = strings.TrimSpace(name), strings.TrimSpace(artist)
	if name == "" {
		return artist
	}
	if artist == "" {
		return name
	}
	return name + " - " + artist
}

func linkMusicCandidate(ctx context.Context, client *http.Client, mediaURL, referer, title, ext, page string) ([]nativeLinkCandidate, error) {
	if strings.TrimSpace(mediaURL) == "" {
		return nil, errors.New("没有找到可播放的音频地址")
	}
	if title == "" {
		title = "音频"
	}
	if ext == "" {
		ext = "mp3"
	}
	return []nativeLinkCandidate{linkDirectCandidate(ctx, client, mediaURL, referer, title, ext, page)}, nil
}

func linkParseNetEaseID(address string) string {
	parsed, err := url.Parse(address)
	if err != nil {
		return ""
	}
	combined := parsed.Path + parsed.Fragment
	if strings.Contains(combined, "/album") || strings.Contains(combined, "/playlist") {
		return ""
	}
	if id := parsed.Query().Get("id"); regexp.MustCompile(`^\d+$`).MatchString(id) {
		return id
	}
	fragment := strings.TrimPrefix(parsed.Fragment, "/")
	if query := strings.IndexByte(fragment, '?'); query >= 0 {
		fragment = fragment[query+1:]
	}
	if values, err := url.ParseQuery(fragment); err == nil {
		if id := values.Get("id"); regexp.MustCompile(`^\d+$`).MatchString(id) {
			return id
		}
	}
	if match := regexp.MustCompile(`/song/(\d+)`).FindStringSubmatch(combined); len(match) > 1 {
		return match[1]
	}
	return ""
}

func resolveNeteaseMusic(ctx context.Context, client *http.Client, address string) ([]nativeLinkCandidate, error) {
	final := address
	if linkHostOf(address) == "163cn.tv" {
		if resolved, err := linkResolveRedirect(ctx, client, address, nativeLinkUserAgent); err == nil {
			final = resolved
		}
	}
	id := linkParseNetEaseID(final)
	if id == "" {
		return nil, errors.New("无法识别网易云歌曲链接，请粘贴单曲分享链接")
	}
	detail, err := linkFetchJSON(ctx, client,
		fmt.Sprintf("https://music.163.com/api/song/detail/?id=%s&ids=%%5B%s%%5D", id, id),
		linkNeteaseReferer, nativeLinkUserAgent)
	if err != nil {
		return nil, err
	}
	title, artist := "", ""
	if songs, ok := detail["songs"].([]any); ok && len(songs) > 0 {
		if song, ok := songs[0].(map[string]any); ok {
			title = linkText(song["name"], "")
			var names []string
			if artists, ok := song["artists"].([]any); ok {
				for _, raw := range artists {
					if row, ok := raw.(map[string]any); ok {
						if name := linkText(row["name"], ""); name != "" {
							names = append(names, name)
						}
					}
				}
			}
			artist = strings.Join(names, " / ")
		}
	}
	mediaURL := ""
	for _, br := range []string{"320000", "192000", "128000", "96000"} {
		payload, err := linkFetchJSON(ctx, client,
			fmt.Sprintf("https://music.163.com/api/song/enhance/player/url?ids=%%5B%s%%5D&br=%s", id, br),
			linkNeteaseReferer, nativeLinkUserAgent)
		if err != nil {
			continue
		}
		rows, _ := payload["data"].([]any)
		if len(rows) == 0 {
			continue
		}
		row, _ := rows[0].(map[string]any)
		if candidate := linkText(row["url"], ""); candidate != "" && linkInt(row["code"]) == 200 {
			mediaURL = candidate
			break
		}
	}
	if mediaURL == "" {
		return nil, errors.New("网易云音乐没有可用播放地址，可能需要登录或该歌曲受限")
	}
	title = linkMusicTitle(title, artist)
	if title == "" {
		title = "网易云音乐 " + id
	}
	return linkMusicCandidate(ctx, client, mediaURL, linkNeteaseReferer, title, "mp3", final)
}

func linkParseQQMid(address string) string {
	parsed, err := url.Parse(address)
	if err != nil {
		return ""
	}
	host := strings.ToLower(parsed.Hostname())
	if host != "qq.com" && !strings.HasSuffix(host, ".qq.com") {
		return ""
	}
	for _, key := range []string{"songmid", "songMid", "mid"} {
		if value := parsed.Query().Get(key); linkQQMidPattern.MatchString(value) {
			return value
		}
	}
	if match := linkQQPathPattern.FindStringSubmatch(parsed.Path); len(match) > 1 {
		return match[1]
	}
	return ""
}

func resolveQQMusic(ctx context.Context, client *http.Client, address string) ([]nativeLinkCandidate, error) {
	mid := linkParseQQMid(address)
	if mid == "" {
		return nil, errors.New("无法识别 QQ 音乐链接，请粘贴单曲分享链接")
	}
	title, artist := "", ""
	if detail, err := linkFetchJSON(ctx, client,
		"https://c.y.qq.com/v8/fcg-bin/fcg_play_single_song.fcg?songmid="+url.QueryEscape(mid)+"&platform=yqq&format=json",
		linkQQReferer, nativeLinkUserAgent); err == nil {
		if rows, ok := detail["data"].([]any); ok && len(rows) > 0 {
			if song, ok := rows[0].(map[string]any); ok {
				title = linkText(song["name"], linkText(song["title"], ""))
				var names []string
				if singers, ok := song["singer"].([]any); ok {
					for _, raw := range singers {
						if row, ok := raw.(map[string]any); ok {
							if name := linkText(row["name"], ""); name != "" {
								names = append(names, name)
							}
						}
					}
				}
				artist = strings.Join(names, " / ")
			}
		}
	}
	qualities := []struct{ prefix, ext string }{
		{"M800", "mp3"}, {"M500", "mp3"}, {"C400", "m4a"}, {"F000", "flac"},
	}
	songmids := make([]string, len(qualities))
	songtypes := make([]int, len(qualities))
	filenames := make([]string, len(qualities))
	for index, quality := range qualities {
		songmids[index] = mid
		filenames[index] = quality.prefix + mid + "." + quality.ext
	}
	guid := strconv.FormatInt(1000000000+time.Now().UnixNano()%900000000, 10)
	payload, err := json.Marshal(map[string]any{
		"comm": map[string]any{"uin": 0, "format": "json", "ct": 24, "cv": 0, "platform": "yqq", "needNewCode": 0},
		"req_1": map[string]any{
			"module": "vkey.GetVkeyServer",
			"method": "CgiGetVkey",
			"param": map[string]any{
				"guid": guid, "songmid": songmids, "songtype": songtypes,
				"uin": "0", "loginflag": 1, "platform": "20", "filename": filenames,
			},
		},
	})
	if err != nil {
		return nil, errors.New("QQ 音乐请求生成失败")
	}
	response, err := linkPostJSON(ctx, client, "https://u.y.qq.com/cgi-bin/musicu.fcg",
		"https://y.qq.com/portal/player.html", "https://y.qq.com", nativeLinkUserAgent, payload)
	if err != nil {
		return nil, err
	}
	req, _ := response["req_1"].(map[string]any)
	if linkInt(req["code"]) != 0 {
		return nil, fmt.Errorf("QQ 音乐接口返回异常（code=%d）", linkInt(req["code"]))
	}
	data, _ := req["data"].(map[string]any)
	sip := ""
	if rows, ok := data["sip"].([]any); ok && len(rows) > 0 {
		sip = linkText(rows[0], "")
	}
	mediaURL, ext := "", "mp3"
	if rows, ok := data["midurlinfo"].([]any); ok {
		for _, raw := range rows {
			item, _ := raw.(map[string]any)
			purl := linkText(item["purl"], "")
			if purl == "" {
				continue
			}
			if sip == "" {
				sip = "http://aqqmusic.tc.qq.com/"
			}
			mediaURL = strings.TrimRight(sip, "/") + "/" + strings.TrimLeft(purl, "/")
			ext = linkMediaExtFromName(linkText(item["filename"], purl))
			break
		}
	}
	if mediaURL == "" {
		return nil, errors.New("QQ 音乐没有匿名可用的播放地址，该歌曲可能需要登录或会员")
	}
	title = linkMusicTitle(title, artist)
	if title == "" {
		title = "QQ 音乐 " + mid
	}
	return linkMusicCandidate(ctx, client, mediaURL, linkQQReferer, title, ext, address)
}

func linkParseKuwoRID(address string) string {
	parsed, err := url.Parse(address)
	if err != nil {
		return ""
	}
	host := strings.ToLower(parsed.Hostname())
	if host != "kuwo.cn" && !strings.HasSuffix(host, ".kuwo.cn") {
		return ""
	}
	for _, key := range []string{"musicId", "musicid", "rid"} {
		value := strings.TrimPrefix(strings.TrimSpace(parsed.Query().Get(key)), "MUSIC_")
		if regexp.MustCompile(`^\d{3,}$`).MatchString(value) {
			return value
		}
	}
	if match := linkKuwoPathRID.FindStringSubmatch(parsed.Path + parsed.Fragment); len(match) > 1 {
		return match[1]
	}
	return ""
}

func linkKuwoMeta(ctx context.Context, client *http.Client, rid string) (string, string) {
	title, artist := "", ""
	if payload, err := linkFetchJSON(ctx, client,
		"https://m.kuwo.cn/newh5/singles/songinfoandlrc?musicId="+url.QueryEscape(rid),
		linkKuwoReferer, nativeLinkUserAgent); err == nil {
		if data, ok := payload["data"].(map[string]any); ok {
			if info, ok := data["songinfo"].(map[string]any); ok {
				title = linkText(info["songName"], linkText(info["name"], ""))
				artist = linkText(info["artist"], "")
			}
		}
	}
	if title == "" {
		if probe, err := fetchLinkProbeUA(ctx, client,
			"https://www.kuwo.cn/play_detail/"+url.PathEscape(rid),
			"https://www.kuwo.cn/", nativeLinkUserAgent, nativeLinkPageLimit); err == nil {
			if match := linkHTMLTitle.FindSubmatch(probe.Body); len(match) > 1 {
				raw := html.UnescapeString(strings.TrimSpace(string(match[1])))
				parts := strings.Split(raw, "_")
				if len(parts) > 0 {
					title = strings.TrimSpace(parts[0])
				}
				if len(parts) > 1 {
					artist = strings.TrimSpace(parts[1])
				}
			}
		}
	}
	return title, artist
}

func resolveKuwoMusic(ctx context.Context, client *http.Client, address string) ([]nativeLinkCandidate, error) {
	rid := linkParseKuwoRID(address)
	if rid == "" {
		return nil, errors.New("无法识别酷我音乐歌曲链接，请粘贴单曲分享链接")
	}
	mediaURL, ext := "", "mp3"
	if payload, err := linkFetchJSON(ctx, client,
		"https://mobi.kuwo.cn/mobi.s?f=web&source=jiakong&type=convert_url_with_sign&rid="+url.QueryEscape(rid),
		linkKuwoReferer, nativeLinkUserAgent); err == nil {
		if data, ok := payload["data"].(map[string]any); ok {
			mediaURL = linkText(data["url"], "")
			switch strings.ToLower(linkText(data["format"], "")) {
			case "flac":
				ext = "flac"
			case "aac", "m4a":
				ext = "m4a"
			case "mp3":
				ext = "mp3"
			}
		}
	}
	if mediaURL == "" {
		if text, err := linkFetchText(ctx, client,
			"http://antiserver.kuwo.cn/anti.s?type=convert_url&format=mp3&response=url&rid=MUSIC_"+url.QueryEscape(rid),
			linkKuwoReferer, nativeLinkUserAgent, 4096); err == nil {
			value := strings.TrimSpace(text)
			if strings.HasPrefix(value, "http://") || strings.HasPrefix(value, "https://") {
				mediaURL = value
			}
		}
	}
	if mediaURL == "" {
		return nil, errors.New("酷我音乐没有公开可用的播放地址")
	}
	title, artist := linkKuwoMeta(ctx, client, rid)
	title = linkMusicTitle(title, artist)
	if title == "" {
		title = "酷我音乐 " + rid
	}
	return linkMusicCandidate(ctx, client, mediaURL, linkKuwoReferer, title, ext, address)
}

func linkParseKugouHash(address string) string {
	parsed, err := url.Parse(address)
	if err != nil {
		return ""
	}
	host := strings.ToLower(parsed.Hostname())
	if host != "kugou.com" && !strings.HasSuffix(host, ".kugou.com") {
		return ""
	}
	for _, key := range []string{"hash", "h"} {
		value := strings.ToLower(strings.TrimSpace(parsed.Query().Get(key)))
		if linkKugouHash.MatchString(value) {
			return value
		}
	}
	fragment := strings.TrimLeft(parsed.Fragment, "/")
	if match := linkKugouFragHash.FindStringSubmatch(fragment); len(match) > 1 {
		return strings.ToLower(match[1])
	}
	return ""
}

func resolveKugouMusic(ctx context.Context, client *http.Client, address string) ([]nativeLinkCandidate, error) {
	hash := linkParseKugouHash(address)
	if hash == "" {
		return nil, errors.New("无法识别酷狗音乐链接，请粘贴单曲分享链接")
	}
	payload, err := linkFetchJSON(ctx, client,
		"https://m.kugou.com/app/i/getSongInfo.php?cmd=playInfo&hash="+url.QueryEscape(hash),
		linkKugouReferer, nativeLinkUserAgent)
	if err != nil {
		return nil, err
	}
	mediaURL := linkText(payload["url"], "")
	if mediaURL == "" {
		if reason := linkText(payload["error"], ""); reason != "" {
			return nil, errors.New("酷狗音乐：" + reason)
		}
		return nil, errors.New("酷狗音乐没有公开可用的播放地址，该歌曲可能需要付费或登录")
	}
	title := linkMusicTitle(linkText(payload["songName"], linkText(payload["fileName"], "")), linkText(payload["author_name"], linkText(payload["singerName"], "")))
	if title == "" {
		title = "酷狗音乐 " + hash[:8]
	}
	ext := strings.ToLower(linkText(payload["extName"], "mp3"))
	if ext == "" {
		ext = "mp3"
	}
	return linkMusicCandidate(ctx, client, mediaURL, linkKugouReferer, title, ext, address)
}

func linkMediaExtFromName(name string) string {
	ext := strings.TrimPrefix(strings.ToLower(path.Ext(name)), ".")
	if ext == "" {
		return "mp3"
	}
	return ext
}
