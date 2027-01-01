package core

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"time"
)

type TextRequest struct {
	URL       string
	Referer   string
	UserAgent string
	Cookie    string
	NoCache   bool
	Body      []byte
	Mirrors   []string
}

type TextResponse struct {
	Body string
	URL  string
}

type HTTPRequest struct {
	Label   string
	Method  string
	URL     string
	Header  map[string]string
	Body    []byte
	Limit   int64
	Timeout time.Duration

	AcceptJSONStatus  []int
	FollowRedirects   bool
	NoRedirect        bool
	AnyStatus         bool
	Direct            bool
	PublicNetworkOnly bool
	Ticket            uint64
	ValidateRedirect  func(*http.Request, []*http.Request) error
}

type HTTPResponse struct {
	Status    int
	Code      string
	Header    map[string][]string
	Body      []byte
	Protocol  string
	URL       string
	Blocked   bool
	Oversized bool
}

func (d *Downloader) ResolveRedirect(ctx context.Context, raw string) (string, error) {
	if !IsProviderHTTPMediaURL(raw) {
		return "", errors.New("请求地址无效")
	}
	client := *d.directClient()
	client.Timeout = 8 * time.Second
	client.Jar = nil
	client.CheckRedirect = func(*http.Request, []*http.Request) error {
		return http.ErrUseLastResponse
	}
	current := raw
	for hop := 0; hop < 5; hop++ {
		request, err := http.NewRequestWithContext(ctx, http.MethodHead, current, nil)
		if err != nil {
			return "", err
		}
		request.Header.Set("User-Agent", UserAgent)
		response, err := client.Do(request)
		if err != nil {
			if response != nil && response.Body != nil {
				response.Body.Close()
			}
			return "", err
		}
		_, _ = io.Copy(io.Discard, io.LimitReader(response.Body, 4096))
		response.Body.Close()
		switch response.StatusCode {
		case http.StatusMovedPermanently, http.StatusFound, http.StatusSeeOther, http.StatusTemporaryRedirect, http.StatusPermanentRedirect:
			location := strings.TrimSpace(response.Header.Get("Location"))
			if location == "" {
				return "", errors.New("重定向缺少目标地址")
			}
			next, err := request.URL.Parse(location)
			if err != nil || !IsProviderHTTPMediaURL(next.String()) {
				return "", errors.New("重定向目标地址无效")
			}
			target := next.String()
			if !strings.EqualFold(next.Host, request.URL.Host) {
				return target, nil
			}
			current = target
		default:
			if response.StatusCode >= 200 && response.StatusCode < 300 {
				return current, nil
			}
			return "", fmt.Errorf("HTTP %d", response.StatusCode)
		}
	}
	return "", errors.New("重定向次数过多")
}

type PlaylistError struct{ Body []byte }

func (*PlaylistError) Error() string {
	return "站源未返回有效的播放列表，链接可能已失效"
}

type Host interface {
	Reserve(ctx context.Context, address, lane string) (ticket uint64, err error)
	Retries() int
	MaxPages() int
	Fetch(ctx context.Context, request HTTPRequest) (HTTPResponse, error)
	ResolveRedirect(ctx context.Context, raw string) (string, error)
	BaseURL(source string) string
	PreferredSite(source string) string
	RememberSite(source, site string)
	FetchText(ctx context.Context, request TextRequest) (TextResponse, error)
	FetchPlaylist(ctx context.Context, address, referer string, credentials *MediaCredentials, transform MediaTransform) (playlist, finalURL string, err error)
	LoadState(name string) ([]byte, error)
	SaveState(name string, data []byte) error
	PrepareWebMedia(ctx context.Context, media ProviderMedia, sourceName string) (ProviderMedia, error)
	FinishMedia(ctx context.Context, media ProviderMedia, source string) (ProviderMedia, error)
}

func (d *Downloader) FetchText(ctx context.Context, request TextRequest) (TextResponse, error) {
	responses := &playbackResponseURLs{}
	ctx = context.WithValue(ctx, playbackResponseURLsKey{}, responses)
	if request.UserAgent != "" {
		ctx = context.WithValue(ctx, providerTextUserAgentKey{}, request.UserAgent)
	}
	if request.Cookie != "" {
		ctx = context.WithValue(ctx, providerTextCookieKey{}, request.Cookie)
	}
	if request.NoCache {
		ctx = context.WithValue(ctx, providerTextNoCacheKey{}, true)
	}
	if len(request.Mirrors) > 0 {
		ctx = context.WithValue(ctx, providerTextMirrorsKey{}, request.Mirrors)
	}
	body, err := d.fetchProviderRequest(ctx, request.URL, request.Referer, request.Body)
	if err != nil {
		return TextResponse{}, err
	}
	address := request.URL
	if actual, found := responses.values.Load(request.URL); found {
		address = actual.(string)
	}
	return TextResponse{Body: body, URL: address}, nil
}

func (d *Downloader) PrepareWebMedia(ctx context.Context, media ProviderMedia, sourceName string) (ProviderMedia, error) {
	return d.prepareWebProviderMedia(ctx, media, sourceName)
}

func (d *Downloader) FinishMedia(ctx context.Context, media ProviderMedia, source string) (ProviderMedia, error) {
	return d.finishProviderMedia(ctx, media, source)
}

func (d *Downloader) FetchPlaylist(ctx context.Context, address, referer string, credentials *MediaCredentials, transform MediaTransform) (string, string, error) {
	if credentials != nil {
		ctx = providerMediaContext(ctx, credentials)
	}
	return d.fetchMediaPlaylist(ctx, address, referer, transform.Playlist)
}

func (d *Downloader) Fetch(ctx context.Context, input HTTPRequest) (HTTPResponse, error) {
	var queued time.Duration
	if input.Ticket != 0 {
		entry, reserved := d.popReservation(input.Ticket)
		if !reserved {
			return HTTPResponse{}, errors.New("站源请求名额已失效")
		}
		queued = entry.queued
		defer entry.release()
		readOnly := (input.Method == http.MethodGet || input.Method == http.MethodHead) && len(input.Body) == 0
		if !nativeSameOriginURLs(entry.address, input.URL) || entry.readOnly && !readOnly {
			return HTTPResponse{}, errors.New("站源请求与预约名额不匹配")
		}
		if readOnly && entry.backgroundGate != nil {
			d.limiter.mu.Lock()
			entry.backgroundGate.backgroundRead = true
			d.limiter.notifyLocked()
			d.limiter.mu.Unlock()
		}
	}
	limit, timeout := input.Limit, input.Timeout
	if limit <= 0 {
		limit = 4 << 20
	}
	if backgroundRequest(ctx) && (timeout <= 0 || timeout > 8*time.Second) {
		timeout = 8 * time.Second
	}
	if timeout > 0 {
		var cancel context.CancelFunc
		ctx, cancel = context.WithTimeout(ctx, timeout)
		defer cancel()
	}
	if input.PublicNetworkOnly {
		ctx = withPublicNetworkOnly(ctx)
	}
	var payload io.Reader
	if input.Body != nil {
		payload = bytes.NewReader(input.Body)
	}
	request, err := http.NewRequestWithContext(ctx, input.Method, input.URL, payload)
	if err != nil {
		return HTTPResponse{}, fmt.Errorf("无法创建%s请求", input.Label)
	}
	for name, value := range input.Header {
		request.Header.Set(name, value)
	}
	if input.Ticket == 0 && d.limiter != nil {
		var release func()
		release, queued, err = d.waitForRequest(request, "fetch")
		if err != nil {
			return HTTPResponse{}, err
		}
		defer release()
	}
	base := d.client
	if input.Direct {
		base = d.directClient()
	}
	transport := *base
	switch {
	case input.NoRedirect:
		transport.Jar = nil
		transport.CheckRedirect = func(*http.Request, []*http.Request) error {
			return http.ErrUseLastResponse
		}
	case !input.FollowRedirects:
		origin := ProviderMediaOrigin(request.URL)
		if moduleSessionFromContext(ctx) == nil {
			transport.Jar = nil
		}
		previousRedirect := transport.CheckRedirect
		transport.CheckRedirect = func(next *http.Request, via []*http.Request) error {
			if len(via) >= 5 || ProviderMediaOrigin(next.URL) != origin {
				return fmt.Errorf("%s接口重定向地址异常", input.Label)
			}
			if previousRedirect != nil {
				return previousRedirect(next, via)
			}
			return nil
		}
	case input.ValidateRedirect != nil:
		previousRedirect := transport.CheckRedirect
		transport.CheckRedirect = func(next *http.Request, via []*http.Request) error {
			stripSensitiveCrossHostHeaders(next, via)
			if err := input.ValidateRedirect(next, via); err != nil {
				return err
			}
			if previousRedirect != nil {
				return previousRedirect(next, via)
			}
			return nil
		}
	}
	response, err := d.timedRequest(moduleSessionClient(&transport, request), request, "fetch", queued)
	if err != nil {
		return HTTPResponse{}, fmt.Errorf("%s：%w", input.Label, classifyTransportFailure(err))
	}
	defer response.Body.Close()
	if d.limiter != nil {
		d.limiter.observe(request, response)
	}
	result, failure, bodyErr := readSourceResponse(response, limit)
	result.URL = request.URL.String()
	if response.Request != nil && response.Request.URL != nil {
		result.URL = response.Request.URL.String()
	}
	if bodyErr == nil && slices.Contains(input.AcceptJSONStatus, result.Status) && !result.Blocked && json.Valid(result.Body) {
		return result, nil
	}
	isRedirect := input.NoRedirect && result.Status >= 300 && result.Status < 400
	if result.Blocked || !input.AnyStatus && !isRedirect && (result.Status < 200 || result.Status >= 300) {
		if bodyErr != nil && !input.AnyStatus {
			return result, errors.Join(bodyErr, failure)
		}
		if bodyErr == nil {
			statusErr := d.catalogResponseError(request, response, result.Body)
			if !input.AnyStatus {
				return result, statusErr
			}
		}
	}
	return result, bodyErr
}

func safeStateFileName(name string) string {
	var builder strings.Builder
	for index := 0; index < len(name); index++ {
		character := name[index]
		if character < 0x20 || character == 0x7f ||
			strings.ContainsRune(`<>:"/\|?*`, rune(character)) {
			builder.WriteString(fmt.Sprintf("%%%02X", character))
			continue
		}
		builder.WriteByte(character)
	}
	return builder.String()
}

func (d *Downloader) statePath(name string) (string, error) {
	if name == "" {
		return "", errors.New("站源状态名无效")
	}
	safe := safeStateFileName(name)
	if safe == "." || safe == ".." || safe != filepath.Base(safe) {
		return "", errors.New("站源状态名无效")
	}
	return filepath.Join(d.cfg.dataDir, safe), nil
}

func (d *Downloader) LoadState(name string) ([]byte, error) {
	path, err := d.statePath(name)
	if err != nil {
		return nil, err
	}
	if d.cfg.dataDir == "" {
		return nil, nil
	}
	file, err := os.Open(path)
	if errors.Is(err, fs.ErrNotExist) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	defer file.Close()
	return io.ReadAll(io.LimitReader(file, 1<<20))
}

func (d *Downloader) SaveState(name string, data []byte) error {
	path, err := d.statePath(name)
	if err != nil {
		return err
	}
	if d.cfg.dataDir == "" {
		return errors.New("应用数据目录无效")
	}
	if len(data) == 0 {
		if err := os.Remove(path); err != nil && !errors.Is(err, fs.ErrNotExist) {
			return err
		}
		return nil
	}
	if err := os.MkdirAll(d.cfg.dataDir, 0o700); err != nil {
		return err
	}
	return nativeDownloadWrite(path, data)
}

type reservedMethodKey struct{}

type reservation struct {
	address        string
	readOnly       bool
	backgroundGate *requestGate
	release        func()
	queued         time.Duration
	timer          *time.Timer
	stop           func() bool
}

func (d *Downloader) directTransport() *http.Transport {
	var proxy func(*http.Request) (*url.URL, error)
	if d.proxyRouter != nil {
		proxy = d.proxyRouter.proxy
	}
	transport := newCoreTransport(proxy, d.cfg.InsecureTLS)
	if d.cfg.InsecureTLS && transport.TLSClientConfig != nil {
		transport.TLSClientConfig.InsecureSkipVerify = true
	}
	return transport
}

func (d *Downloader) directClient() *http.Client {
	d.directOnce.Do(func() {
		if d.client != nil && d.client.Transport != nil {
			client := *d.client
			switch client.Transport.(type) {
			case *http3FallbackTransport, *huangguoBrowserTransport:
				client.Transport = newOriginTransport(d.directTransport())
			}
			d.directMu.Lock()
			d.direct = &client
			d.directMu.Unlock()
			return
		}
		client := &http.Client{
			Transport: newOriginTransport(d.directTransport()),
			CheckRedirect: func(request *http.Request, via []*http.Request) error {
				if len(via) >= 10 {
					return errors.New("站源接口重定向次数过多")
				}
				return nil
			},
		}
		d.directMu.Lock()
		d.direct = client
		d.directMu.Unlock()
	})
	return d.direct
}

const ProviderMaxBodyBytes = 20 * 1024 * 1024

const ProviderTimeout = 12 * time.Second

const reservationLifetime = time.Minute

func (d *Downloader) Retries() int { return d.cfg.Retries }

func (d *Downloader) MaxPages() int { return d.cfg.MaxPagesPerSort }

func (d *Downloader) Reserve(ctx context.Context, address, lane string) (uint64, error) {
	method, _ := ctx.Value(reservedMethodKey{}).(string)
	entry := reservation{address: address, readOnly: method == http.MethodGet || method == http.MethodHead, release: func() {}}
	if lane != "" {
		ctx = context.WithValue(ctx, requestLaneKey{}, lane)
	}
	if d.limiter != nil {
		request, err := http.NewRequestWithContext(ctx, http.MethodGet, address, nil)
		if err != nil {
			return 0, err
		}
		start := time.Now()
		entry.release, err = d.limiter.acquireSlot(ctx, request, entry.readOnly, &entry)
		entry.queued = time.Since(start)
		if err != nil {
			new(networkTiming).record(d, "reserve", entry.queued, nil, err)
			return 0, err
		}
	}
	d.reserveMu.Lock()
	d.reserveNext++
	ticket := d.reserveNext
	if d.reservations == nil {
		d.reservations = map[uint64]reservation{}
	}
	d.reservations[ticket] = entry
	d.reserveMu.Unlock()

	expire := func() {
		d.ReleaseReservation(ticket)
	}
	timer := time.AfterFunc(reservationLifetime, expire)
	stop := context.AfterFunc(ctx, expire)

	d.reserveMu.Lock()
	if current, exists := d.reservations[ticket]; exists {
		current.timer = timer
		current.stop = stop
		d.reservations[ticket] = current
	} else {
		timer.Stop()
		stop()
	}
	d.reserveMu.Unlock()
	return ticket, nil
}

func (d *Downloader) ReleaseReservation(ticket uint64) {
	if ticket == 0 {
		return
	}
	if release, reserved := d.takeReservation(ticket); reserved {
		release()
	}
}

func (d *Downloader) takeReservation(ticket uint64) (func(), bool) {
	entry, ok := d.popReservation(ticket)
	return entry.release, ok
}

func (d *Downloader) popReservation(ticket uint64) (reservation, bool) {
	d.reserveMu.Lock()
	entry, reserved := d.reservations[ticket]
	delete(d.reservations, ticket)
	d.reserveMu.Unlock()
	if !reserved {
		return reservation{}, false
	}
	if entry.timer != nil {
		entry.timer.Stop()
	}
	if entry.stop != nil {
		entry.stop()
	}
	return entry, true
}

func (d *Downloader) PreferredSite(source string) string {
	d.providerMu.Lock()
	defer d.providerMu.Unlock()
	return d.providerHosts[source]
}

func (d *Downloader) RememberSite(source, site string) {
	d.providerMu.Lock()
	if d.providerHosts[source] == site {
		d.providerMu.Unlock()
		return
	}
	if d.providerHosts == nil {
		d.providerHosts = map[string]string{}
	}
	d.providerHosts[source] = site
	d.providerMu.Unlock()
	if descriptor, ok := registeredDescriptor(source); ok && descriptor.BrowserFingerprint {
		browserSiteRevision.Add(1)
	}
}

func (d *Downloader) BaseURL(source string) string { return d.providerBaseURL(source) }
