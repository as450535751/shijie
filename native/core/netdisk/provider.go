package netdisk

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/url"
	"regexp"
	"strings"
)

// Provider 抽象不同网盘的分享解析与直链取流能力。
type Provider interface {
	ID() string
	Match(rawURL string) bool
	Share(ctx context.Context, rawURL string) (*ShareInfo, error)
	ResolveShare(ctx context.Context, rawURL string, index int) (*Playback, error)
}

var (
	shareURLPattern = regexp.MustCompile(`(?i)https?://[^\s"'<>，。；、！？【】（）“”]+`)
	shareIDPattern  = regexp.MustCompile(`^/s/([A-Za-z0-9_-]+)(?:/|$)`)
	passcodeValue   = regexp.MustCompile(`^[A-Za-z0-9]{4}$`)
	passcodePattern = regexp.MustCompile(`(?:提取码[：:\s]*|\b(?:pwd|passcode)=)([A-Za-z0-9]{4})\b`)
)

type shareLink struct {
	provider string
	url      string
	id       string
	passcode string
}

func parseShareLink(raw string) shareLink {
	text := strings.TrimSpace(raw)
	if strings.HasPrefix(strings.ToLower(text), "push://") {
		text = strings.TrimSpace(text[len("push://"):])
	}
	bare := !strings.Contains(text, "://") && strings.Contains(text, "/s/")
	if bare {
		text = "https://" + text
	}
	matches := shareURLPattern.FindAllStringIndex(text, -1)
	for _, match := range matches {
		start, end := match[0], match[1]
		if i := strings.Index(text[start:end], "提取码"); i >= 0 {
			end = start + i
		}
		link := parseShareCandidate(strings.TrimRight(text[start:end], ".,;!)]"))
		if link.provider == "" {
			continue
		}
		if bare {
			link.url = strings.TrimPrefix(link.url, "https://")
		}
		if len(matches) == 1 && link.provider != "alipan" && link.passcode == "" {
			link.addTextPasscode(text[:start] + " " + text[end:])
		}
		return link
	}
	return shareLink{}
}

func parseShareCandidate(candidate string) shareLink {
	u, err := url.Parse(candidate)
	if err != nil || u.User != nil {
		return shareLink{}
	}
	id := shareIDPattern.FindStringSubmatch(u.EscapedPath())
	if id == nil {
		return shareLink{}
	}
	link := shareLink{id: id[1], url: candidate}
	switch strings.ToLower(u.Host) {
	case "pan.quark.cn":
		link.provider = "quark"
	case "drive.uc.cn":
		link.provider = "uc"
	case "alipan.com", "www.alipan.com", "aliyundrive.com", "www.aliyundrive.com":
		link.provider = "alipan"
	default:
		return shareLink{}
	}
	if u.RawQuery == "" && !u.ForceQuery {
		link.url, _, _ = strings.Cut(link.url, "#")
	}
	if strings.HasSuffix(id[0], "/") {
		link.url = strings.Replace(link.url, u.EscapedPath(), "/s/"+link.id, 1)
	}
	query := u.Query()
	for _, key := range []string{"pwd", "passcode"} {
		for _, value := range query[key] {
			if passcodeValue.MatchString(value) {
				link.passcode = value
				return link
			}
		}
	}
	return link
}

func (link *shareLink) addTextPasscode(text string) {
	m := passcodePattern.FindStringSubmatch(text)
	if m == nil {
		return
	}
	link.passcode = m[1]
	base, fragment, hasFragment := strings.Cut(link.url, "#")
	separator := "?"
	if strings.Contains(base, "?") {
		separator = "&"
	}
	link.url = base + separator + "pwd=" + link.passcode
	if hasFragment {
		link.url += "#" + fragment
	}
}

// ExtractShareURL 从文本或 push:// 协议中提取网盘分享链接。
func ExtractShareURL(raw string) string {
	return parseShareLink(raw).url
}

// DetectProvider 识别分享链接所属网盘标识。
func DetectProvider(raw string) string {
	return parseShareLink(raw).provider
}

func ProviderFor(raw string, store *Store) (Provider, error) {
	id := DetectProvider(raw)
	var newClient func(*Credentials) *Quark
	switch id {
	case "quark":
		newClient = NewQuark
	case "uc":
		newClient = NewUC
	case "alipan":
		return nil, fmt.Errorf("%w：阿里云盘", ErrUnsupportedProvider)
	default:
		return nil, ErrBadShare
	}
	var creds *Credentials
	if store != nil {
		var err error
		creds, err = store.Get(id)
		if err != nil && !errors.Is(err, ErrNotLoggedIn) {
			return nil, errors.New("无法读取网盘登录状态")
		}
	}
	return newClient(creds), nil
}

func (q *Quark) ID() string { return q.prov() }

func (q *Quark) Match(rawURL string) bool {
	return DetectProvider(rawURL) == q.ID()
}

// CleanupTemp 清理夸克网盘根目录下的 guoapp_tmp 临时目录，返回清理的文件数。
func (q *Quark) CleanupTemp(ctx context.Context) (int, error) {
	if !q.ready() {
		return 0, ErrNotLoggedIn
	}
	reply, err := q.do(ctx, "file/sort"+quarkPR+"&pdir_fid=0&_page=1&_size=100", nil)
	if err != nil {
		return 0, err
	}
	var rootData struct {
		List []struct {
			FID      string `json:"fid"`
			FileName string `json:"file_name"`
			Dir      bool   `json:"dir"`
		} `json:"list"`
	}
	if err := json.Unmarshal(reply.Data, &rootData); err != nil {
		return 0, err
	}
	var tmpFID string
	for _, item := range rootData.List {
		if item.Dir && item.FileName == quarkTmpDir {
			tmpFID = item.FID
			break
		}
	}
	if tmpFID == "" {
		return 0, nil
	}

	childReply, err := q.do(ctx, "file/sort"+quarkPR+"&pdir_fid="+url.QueryEscape(tmpFID)+"&_page=1&_size=200", nil)
	if err != nil {
		return 0, err
	}
	var childData struct {
		List []struct {
			FID string `json:"fid"`
		} `json:"list"`
	}
	if err := json.Unmarshal(childReply.Data, &childData); err != nil {
		return 0, err
	}
	fids := make([]string, 0, len(childData.List))
	for _, item := range childData.List {
		if item.FID != "" {
			fids = append(fids, item.FID)
		}
	}
	if len(fids) == 0 {
		return 0, nil
	}
	body := map[string]any{
		"action_type":  2,
		"filelist":     fids,
		"exclude_fids": []string{},
	}
	delReply, err := q.do(ctx, "file/delete"+quarkPR, body)
	if err != nil {
		return 0, err
	}
	if delReply.Status != 0 && delReply.Status != 200 {
		if delReply.Message != "" {
			return 0, errors.New(delReply.Message)
		}
		return 0, errors.New("清理临时目录失败")
	}
	return len(fids), nil
}
