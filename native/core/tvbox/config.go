package tvbox

import (
	"context"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"runtime"
	"slices"
	"strings"

	"duanjuapp/native/core/internal/mirror"
)

type SiteKind string

const (
	KindCMS SiteKind = "cms"
	KindT4  SiteKind = "t4"
	KindJar SiteKind = "jar"
)

type FlexInt int

func (f *FlexInt) UnmarshalJSON(data []byte) error {
	s := strings.TrimSpace(string(data))
	if s == "" || s == "null" {
		*f = 0
		return nil
	}
	if strings.HasPrefix(s, `"`) && strings.HasSuffix(s, `"`) {
		s = strings.Trim(s, `"`)
	}
	if s == "" {
		*f = 0
		return nil
	}
	var n int
	if _, err := fmt.Sscanf(s, "%d", &n); err != nil {
		return nil
	}
	*f = FlexInt(n)
	return nil
}

type Site struct {
	Key                string   `json:"key"`
	Name               string   `json:"name"`
	Type               FlexInt  `json:"type"`
	API                string   `json:"api"`
	Searchable         FlexInt  `json:"searchable"`
	QuickSearch        FlexInt  `json:"quickSearch"`
	Filterable         FlexInt  `json:"filterable"`
	Ext                any      `json:"ext,omitempty"`
	DetailURL          string   `json:"detailUrl,omitempty"`
	ExcludedCategories []string `json:"excludeCategories,omitempty"`
	Adult              bool     `json:"adult,omitempty"`
	Kind               SiteKind `json:"kind"`
	Supported          bool     `json:"supported"`
}

type ParseItem struct {
	Name string  `json:"name"`
	Type FlexInt `json:"type"`
	URL  string  `json:"url"`
}

type Config struct {
	Spider     string      `json:"spider,omitempty"`
	Sites      []Site      `json:"sites"`
	Parses     []ParseItem `json:"parses,omitempty"`
	UsedMirror bool        `json:"-"`
}

// FetchConfig 下载并解析饭太硬 / TVBox 订阅配置。
//
// 直连失败时会自动换成 GitHub 加速镜像重试：国内网络下 raw.githubusercontent.com
// 常常 ping 得通但 TLS 握手被掐，用户只会看到一句"订阅请求失败"。
func FetchConfig(ctx context.Context, client *http.Client, rawURL string) (*Config, error) {
	u := strings.TrimSpace(rawURL)
	if !strings.HasPrefix(u, "http://") && !strings.HasPrefix(u, "https://") {
		return nil, errors.New("订阅地址必须以 http:// 或 https:// 开头")
	}
	if client == nil {
		client = http.DefaultClient
	}
	candidates := MirrorCandidates(u)
	for i, candidate := range candidates {
		if err := ctx.Err(); err != nil {
			return nil, err
		}
		attempt, cancel := mirror.Attempt(ctx, i, len(candidates))
		body, err := fetchConfigBody(attempt, client, candidate)
		cancel()
		if ctx.Err() != nil {
			return nil, ctx.Err()
		}
		if err == nil {
			cfg, parseErr := ParseConfig(body)
			if i > 0 && i+1 < len(candidates) &&
				(parseErr != nil || !slices.ContainsFunc(cfg.Sites, func(s Site) bool { return s.Supported })) {
				continue
			}
			if parseErr != nil {
				return nil, parseErr
			}
			cfg.UsedMirror = i > 0
			return cfg, nil
		}
		if i+1 < len(candidates) && (mirror.Retryable(err) || i > 0 && mirror.NotFound(err)) {
			continue
		}
		if i == 0 {
			return nil, errors.New(mirror.Message(err))
		}
		return nil, fmt.Errorf("已尝试原地址和 %d 个镜像：%s", i, mirror.Message(err))
	}
	return nil, errors.New("订阅请求失败")
}

// MirrorCandidates 返回依次尝试的订阅地址：先直连，再按需走 GitHub 加速镜像。
func MirrorCandidates(rawURL string) []string {
	u := strings.TrimSpace(rawURL)
	out := []string{u}
	if _, _, _, ok := mirror.GitHubFile(u); !ok {
		return out
	}
	for _, prefix := range mirrorPrefixes {
		out = append(out, prefix+u)
	}
	return out
}

var mirrorPrefixes = []string{"https://ghfast.top/", "https://ghproxy.net/", "https://gh-proxy.com/"}

func fetchConfigBody(ctx context.Context, client *http.Client, u string) ([]byte, error) {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, u, nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("User-Agent", "okhttp/3.15")
	resp, err := client.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return nil, mirror.StatusError(resp)
	}
	return io.ReadAll(io.LimitReader(resp.Body, 8<<20))
}

// ParseConfig 解析原始订阅文本（兼容注释与 **Base64 混淆）。
func ParseConfig(raw []byte) (*Config, error) {
	text := strings.TrimSpace(string(raw))
	text = strings.TrimPrefix(text, "\ufeff")
	if text == "" {
		return nil, errors.New("订阅内容为空")
	}
	if idx := strings.LastIndex(text, "**"); idx >= 0 && !strings.HasPrefix(text, "{") {
		encoded := strings.TrimSpace(text[idx+2:])
		if decoded, err := decodeBase64Flexible(encoded); err == nil {
			text = string(decoded)
		}
	} else if !strings.HasPrefix(text, "{") && !strings.HasPrefix(text, "//") && !strings.HasPrefix(text, "/*") {
		if decoded, err := decodeBase64Flexible(text); err == nil && strings.Contains(string(decoded), "{") {
			text = string(decoded)
		}
	}
	cleaned := stripJSONComments(text)
	var document struct {
		Config
		APISite      json.RawMessage `json:"api_site"`
		APISiteCamel json.RawMessage `json:"apiSite"`
		APISites     json.RawMessage `json:"api_sites"`
	}
	if err := json.Unmarshal([]byte(cleaned), &document); err != nil {
		return nil, fmt.Errorf("订阅 JSON 解析失败: %w", err)
	}
	cfg := document.Config
	cfg.Sites = appendAPISites(cfg.Sites, document.APISite, document.APISiteCamel, document.APISites)
	for i := range cfg.Sites {
		s := &cfg.Sites[i]
		s.Kind, s.Supported = classifySite(*s)
	}
	return &cfg, nil
}

func appendAPISites(sites []Site, lists ...json.RawMessage) []Site {
	seen := make(map[string]bool, len(sites))
	for _, site := range sites {
		seen[apiSiteIdentity(site.API)] = true
	}
	for _, list := range lists {
		var entries []json.RawMessage
		if json.Unmarshal(list, &entries) != nil {
			continue
		}
		for _, raw := range entries {
			var entry struct {
				Name    string          `json:"name"`
				Title   string          `json:"title"`
				API     string          `json:"api"`
				URL     string          `json:"url"`
				Detail  string          `json:"detail"`
				Exclude json.RawMessage `json:"paichu"`
			}
			if json.Unmarshal(raw, &entry) != nil {
				continue
			}
			api := strings.TrimSpace(entry.API)
			if api == "" {
				api = strings.TrimSpace(entry.URL)
			}
			identity := apiSiteIdentity(api)
			if identity == "" || seen[identity] {
				continue
			}
			seen[identity] = true
			name := strings.TrimSpace(entry.Name)
			if name == "" {
				name = strings.TrimSpace(entry.Title)
			}
			if name == "" {
				name = api
			}
			detail := strings.TrimSpace(entry.Detail)
			if apiSiteIdentity(detail) == "" {
				detail = ""
			}
			sum := sha256.Sum256([]byte(identity))
			upperName := strings.ToUpper(name)
			sites = append(sites, Site{
				Key: "api_site_" + hex.EncodeToString(sum[:8]), Name: name,
				Type: 1, API: api, Searchable: 1, QuickSearch: 1, Filterable: 1,
				DetailURL: detail, ExcludedCategories: apiSiteCategoryIDs(entry.Exclude),
				Adult: strings.HasPrefix(upperName, "AV-") ||
					strings.HasPrefix(upperName, "AV|") || strings.HasPrefix(upperName, "AV｜"),
			})
		}
	}
	return sites
}

func apiSiteIdentity(address string) string {
	u, err := url.Parse(strings.TrimSpace(address))
	if err != nil || (u.Scheme != "http" && u.Scheme != "https") || u.Hostname() == "" {
		return ""
	}
	u.Host = strings.ToLower(u.Host)
	u.RawPath = strings.TrimRight(u.EscapedPath(), "/")
	u.Path, _ = url.PathUnescape(u.RawPath)
	u.Fragment, u.RawFragment = "", ""
	return u.String()
}

func apiSiteCategoryIDs(raw json.RawMessage) []string {
	if len(raw) == 0 {
		return nil
	}
	var entries []json.RawMessage
	if json.Unmarshal(raw, &entries) != nil {
		entries = []json.RawMessage{raw}
	}
	var ids []string
	seen := map[string]bool{}
	for _, entry := range entries {
		var value string
		if json.Unmarshal(entry, &value) != nil {
			var number json.Number
			if json.Unmarshal(entry, &number) != nil {
				continue
			}
			value = number.String()
		}
		for _, part := range strings.FieldsFunc(value, func(r rune) bool { return r == ',' || r == '，' }) {
			id := strings.TrimSpace(part)
			if id != "" && !seen[id] {
				seen[id] = true
				ids = append(ids, id)
			}
		}
	}
	return ids
}

func classifySite(s Site) (SiteKind, bool) {
	api := strings.TrimSpace(s.API)
	lowerAPI := strings.ToLower(api)
	isHTTP := strings.HasPrefix(lowerAPI, "http://") || strings.HasPrefix(lowerAPI, "https://")
	isJS := strings.HasSuffix(lowerAPI, ".js") || strings.Contains(lowerAPI, ".js?")
	switch s.Type {
	case 0, 1:
		return KindCMS, isHTTP
	case 4:
		return KindT4, isHTTP && !isJS
	default:
		if isHTTP && !isJS && !strings.HasPrefix(lowerAPI, "csp_") {
			return KindT4, true
		}
		if strings.HasPrefix(lowerAPI, "csp_") {
			return KindJar, runtime.GOOS == "android"
		}
		return KindJar, false
	}
}

func decodeBase64Flexible(s string) ([]byte, error) {
	s = strings.TrimSpace(s)
	if b, err := base64.StdEncoding.DecodeString(s); err == nil {
		return b, nil
	}
	return base64.RawStdEncoding.DecodeString(s)
}

func stripJSONComments(input string) string {
	var out strings.Builder
	out.Grow(len(input))
	inString := false
	escaped := false
	for i := 0; i < len(input); i++ {
		c := input[i]
		if inString {
			out.WriteByte(c)
			if escaped {
				escaped = false
			} else if c == '\\' {
				escaped = true
			} else if c == '"' {
				inString = false
			}
			continue
		}
		if c == '"' {
			inString = true
			out.WriteByte(c)
			continue
		}
		if c == '/' && i+1 < len(input) && input[i+1] == '/' {
			for i < len(input) && input[i] != '\n' {
				i++
			}
			if i < len(input) {
				out.WriteByte('\n')
			}
			continue
		}
		if c == '/' && i+1 < len(input) && input[i+1] == '*' {
			i += 2
			for i+1 < len(input) && !(input[i] == '*' && input[i+1] == '/') {
				i++
			}
			i++
			continue
		}
		out.WriteByte(c)
	}
	return out.String()
}
