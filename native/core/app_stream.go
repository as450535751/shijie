package core

import (
	"bufio"
	"bytes"
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/url"
	"path"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"syscall"
	"time"
)

const streamCopyBufferSize = 128 << 10

var streamCopyBufferPool = sync.Pool{
	New: func() any { return new([streamCopyBufferSize]byte) },
}

type streamWriterOnly struct{ io.Writer }
type streamReaderOnly struct{ io.Reader }

func getStreamCopyBuffer() *[streamCopyBufferSize]byte {
	return streamCopyBufferPool.Get().(*[streamCopyBufferSize]byte)
}

func putStreamCopyBuffer(buf *[streamCopyBufferSize]byte) {
	streamCopyBufferPool.Put(buf)
}

type nativeStreamAsset struct {
	playlistVersion string
	transform       string
	kind            string
	address         string
	localFile       string
	data            []byte
	contentType     string
	total           int64
	etag            string
	modified        string
	warmVideo       nativeVideoVersion
	prefetched      bool
	localOnly       bool
}

func (asset nativeStreamAsset) cacheKind() string {
	if asset.kind == "segment" && asset.transform != "" {
		return decodedSegmentKind
	}
	return asset.kind
}

type nativeStreamSession struct {
	videoCache        nativeSessionVideoCache
	segmentSamples    atomic.Uint32
	transform         MediaTransform
	origin            string
	credentials       *MediaCredentials
	source            string
	mu                sync.Mutex
	assets            map[string]nativeStreamAsset
	referer           string
	key               []byte
	ctx               context.Context
	cancel            context.CancelFunc
	lastUsed          time.Time
	pinned            bool
	entry             string
	prefetchedBytes   int64
	prefetchedSeconds float64
	warmMediaHit      sync.Once
	diagnosticID      string
	cencKey           []byte
	cencAuto          bool
	cencMu            sync.Mutex
	cenc              *cencLayout
	cencPrefix        []byte
	cencPrefixTotal   int64
	sharedMP4         *nativeSharedMP4
	playbackCache     nativePlaybackCacheBinding
	mediaVersion      nativePlaybackMediaVersion
	mediaObserved     bool
	mediaPending      int
	mediaLocal        nativeCompletedPlaybackMedia
	hlsPlayback       nativePlaybackCacheBinding
	hlsPending        int
	hlsMediaObserved  bool
	hlsDecoded        bool
	hlsAddress        string
	hlsIdentity       string
	hlsTotal          int64
}

type nativeStreamServer struct {
	videoDisk    *nativeVideoDiskCache
	mu           sync.Mutex
	listenerMu   sync.Mutex
	downloader   *Downloader
	address      string
	sessions     map[string]*nativeStreamSession
	server       *http.Server
	lan          *http.Server
	lanPort      int
	lanListen    string
	prefetchSlot chan struct{}
}

const nativeStreamCapacity = 8

func (stream *nativeStreamServer) lanOrigin(device string) (string, error) {
	if _, _, err := net.SplitHostPort(device); err != nil {
		device = net.JoinHostPort(device, "80")
	}
	probe, err := net.Dial("udp4", device)
	if err != nil {
		return "", fmt.Errorf("无法确定本机在局域网中的地址：%w", err)
	}
	host := probe.LocalAddr().(*net.UDPAddr).IP.String()
	_ = probe.Close()
	stream.mu.Lock()
	defer stream.mu.Unlock()
	if stream.lan == nil {
		listener, err := net.Listen("tcp4", stream.lanListen)
		if err != nil {
			return "", fmt.Errorf("无法开启局域网投屏服务：%w", err)
		}
		stream.lan = &http.Server{Handler: http.HandlerFunc(stream.nativeServe), ReadHeaderTimeout: 5 * time.Second, IdleTimeout: 30 * time.Second, MaxHeaderBytes: 16384}
		stream.lanPort = listener.Addr().(*net.TCPAddr).Port
		go func(server *http.Server) { _ = server.Serve(listener) }(stream.lan)
	}
	return "http://" + net.JoinHostPort(host, strconv.Itoa(stream.lanPort)), nil
}

func (stream *nativeStreamServer) lanClose() {
	stream.mu.Lock()
	defer stream.mu.Unlock()
	if stream.lan != nil {
		_ = stream.lan.Close()
		stream.lan = nil
	}
}

func (session *nativeStreamSession) lanPlaylist(request *http.Request, body string) string {
	if origin := "http://" + request.Host; origin != session.origin {
		return strings.ReplaceAll(body, session.origin+"/", origin+"/")
	}
	return body
}

func (stream *nativeStreamServer) nativeRequest(request *http.Request) (*http.Response, error) {
	client := *stream.downloader.client
	client.Timeout = 0
	info, _ := request.Context().Value(nativeStreamDiagnosticKey{}).(nativeStreamDiagnostic)
	response, err := stream.downloader.doMediaRequestWithClient(request, &client)
	if err != nil {
		stream.nativeLogError(info, "upstream_error", request.URL.String(), err, "")
		return response, err
	}
	address := request.URL.String()
	if response.Request != nil && response.Request.URL != nil {
		address = response.Request.URL.String()
	}
	if response.StatusCode != http.StatusOK && response.StatusCode != http.StatusPartialContent {
		stream.nativeLog(info, "upstream_status", address, "", response.StatusCode, response.Header.Get("Content-Type"))
	}
	response.Body = &nativeDiagnosticBody{ReadCloser: response.Body, stream: stream, info: info, address: address}
	return response, nil
}

var nativePlaylistURI = regexp.MustCompile(`URI="([^"]+)"`)

func newNativeStreamServer(d *Downloader) (*nativeStreamServer, error) {
	stream := &nativeStreamServer{downloader: d, lanListen: ":0", sessions: map[string]*nativeStreamSession{}}
	if err := stream.startLoopback(); err != nil {
		return nil, err
	}
	return stream, nil
}

// startLoopback requires listenerMu once the stream has been published.
func (stream *nativeStreamServer) startLoopback() error {
	listener, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		recordStreamListener(stream.downloader, "listen_failed", 0, err)
		return errors.New("无法初始化本机播放器")
	}
	server := &http.Server{Handler: http.HandlerFunc(stream.nativeServe), ReadHeaderTimeout: 5 * time.Second, IdleTimeout: 30 * time.Second, MaxHeaderBytes: 16384}
	previous := stream.server
	stream.server = server
	stream.address = "http://" + listener.Addr().String()
	port := listener.Addr().(*net.TCPAddr).Port
	recordStreamListener(stream.downloader, "listen_started", port, nil)
	go func() {
		recordStreamListener(stream.downloader, "listen_exited", port, server.Serve(listener))
	}()
	if previous != nil {
		_ = previous.Close()
	}
	return nil
}

func (stream *nativeStreamServer) ensureLoopback(ctx context.Context) error {
	stream.listenerMu.Lock()
	defer stream.listenerMu.Unlock()
	// iOS can defunct a suspended app's listener without closing its descriptor.
	dialer := net.Dialer{Timeout: 500 * time.Millisecond}
	conn, err := dialer.DialContext(ctx, "tcp4", strings.TrimPrefix(stream.address, "http://"))
	if conn != nil {
		_ = conn.Close()
	}
	if ctx.Err() != nil {
		return ctx.Err()
	}
	if err == nil {
		return nil
	}
	_, portText, _ := net.SplitHostPort(strings.TrimPrefix(stream.address, "http://"))
	port, _ := strconv.Atoi(portText)
	recordStreamListener(stream.downloader, "listen_probe_failed", port, err)
	return stream.startLoopback()
}

func recordStreamListener(d *Downloader, event string, port int, err error) {
	level := "info"
	message := fmt.Sprintf("port=%d", port)
	switch {
	case errors.Is(err, http.ErrServerClosed):
		message += " reason=server_closed"
	case err != nil:
		level = "warning"
		message += " reason=" + nativeStreamError(err)
		var errno syscall.Errno
		if errors.As(err, &errno) {
			message += fmt.Sprintf(" errno=%d", errno)
		}
	}
	d.recordDiagnostic(diagnosticEvent{
		Event: "stream." + event, Level: level, Host: "127.0.0.1", Message: message,
	})
}

func (stream *nativeStreamServer) nativeOpen(source string, media ProviderMedia) (string, string) {
	return stream.nativeOpenMedia(source, media, false)
}

func (stream *nativeStreamServer) nativeOpenMedia(source string, media ProviderMedia, pinned bool) (string, string) {
	tokenBytes := make([]byte, 24)
	if _, err := rand.Read(tokenBytes); err != nil {
		panic(err)
	}
	token := hex.EncodeToString(tokenBytes)
	ctx, cancel := context.WithCancel(providerMediaContext(context.Background(), media.Credentials))
	stream.listenerMu.Lock()
	origin := stream.address
	stream.listenerMu.Unlock()
	session := &nativeStreamSession{
		transform: media.MediaTransform, origin: origin, assets: map[string]nativeStreamAsset{},
		referer: media.Referer, key: media.HLSKey, cencKey: append([]byte(nil), media.CENCKey...),
		ctx: ctx, cancel: cancel, lastUsed: time.Now(), credentials: media.Credentials,
		source: source, diagnosticID: nativeStreamID(token),
	}
	session.pinned = pinned
	if stream.videoDisk != nil && len(media.CENCKey) == 0 {
		session.videoCache.scope = nativeVideoCacheKey(source, nativePlaybackMediaIdentity(media))
	}
	entry := nativeStreamAsset{kind: "media", address: media.URL, contentType: "video/mp4"}
	if nativePlaybackMediaHLS(media) {
		entry.contentType = "application/vnd.apple.mpegurl"
		entry.kind = "entry_playlist"
		entry.transform = session.transform.Playlist
		if media.Playlist != "" {
			entry.data = []byte(media.Playlist)
		}
	}
	session.entry = stream.nativeAsset(token, session, entry)
	if !stream.nativeRegister(token, session) {
		cancel()
		return "", ""
	}
	return session.entry, token
}

func (stream *nativeStreamServer) nativeRegister(token string, session *nativeStreamSession) bool {
	stream.mu.Lock()
	defer stream.mu.Unlock()
	oldest := ""
	for id, old := range stream.sessions {
		if old.pinned {
			continue
		}
		if time.Since(old.lastUsed) > 10*time.Minute {
			stream.nativeCancel(old, "idle_expired")
			delete(stream.sessions, id)
			continue
		}
		if oldest == "" || old.lastUsed.Before(stream.sessions[oldest].lastUsed) {
			oldest = id
		}
	}
	capacity := nativeStreamCapacity
	if !session.pinned {
		capacity--
	}
	if len(stream.sessions) >= capacity {
		if oldest == "" || len(stream.sessions) > capacity {
			return false
		}
		stream.nativeCancel(stream.sessions[oldest], "capacity_eviction")
		delete(stream.sessions, oldest)
	}
	stream.sessions[token] = session
	return true
}

func (stream *nativeStreamServer) nativeCancel(session *nativeStreamSession, reason string) {
	if reason != "release" {
		stream.nativeLog(nativeStreamDiagnostic{session: session.diagnosticID}, "session_cancel", "", "reason="+reason, 0, "")
	}
	session.cancel()
	session.detachSharedMP4()
}

func (stream *nativeStreamServer) nativeRelease(token string) {
	stream.mu.Lock()
	if session := stream.sessions[token]; session != nil {
		stream.nativeCancel(session, "release")
		delete(stream.sessions, token)
	}
	stream.mu.Unlock()
}

func (stream *nativeStreamServer) nativeAsset(token string, session *nativeStreamSession, asset nativeStreamAsset) string {
	identity := asset.contentType
	if asset.transform != "" && asset.kind == "segment" {
		identity = asset.transform
	}
	if asset.playlistVersion != "" {
		identity += "\x00" + asset.playlistVersion
	}
	digest := sha256.Sum256([]byte(asset.address + "\x00" + identity))
	extension := ".ts"
	if parsed, err := url.Parse(asset.address); err == nil {
		switch candidate := strings.ToLower(path.Ext(parsed.Path)); candidate {
		case ".m3u8", ".ts", ".m4s", ".mp4", ".aac", ".m4a", ".mp3", ".vtt", ".webvtt", ".key":
			extension = candidate
		}
	}
	switch asset.contentType {
	case "application/vnd.apple.mpegurl":
		extension = ".m3u8"
	case "application/octet-stream":
		extension = ".key"
	case "video/mp4":
		extension = ".mp4"
	}
	id := hex.EncodeToString(digest[:12]) + extension
	session.mu.Lock()
	if previous, found := session.assets[id]; !found || len(previous.data) == 0 || len(asset.data) > 0 {
		session.assets[id] = asset
	}
	session.mu.Unlock()
	return session.origin + "/" + token + "/" + id
}

func (stream *nativeStreamServer) nativeRewrite(token string, session *nativeStreamSession, body, base string) (string, error) {
	if stream.downloader.filterHLSAdsEnabled() {
		body = FilterHLSAds(body, base)
	}
	parsedBase, baseErr := url.Parse(base)
	lines := strings.Split(strings.ReplaceAll(body, "\r\n", "\n"), "\n")
	var playlistVersion string
	if session.videoCache.scope != "" && nativeHLSEnded(lines) {
		playlistVersion = nativeVideoCacheKey(base, strings.TrimSpace(strings.TrimPrefix(body, "\ufeff")))
	}
	output := make([]string, 0, len(lines))
	nextPlaylist := false
	var transform hlsTransformState
	for _, line := range lines {
		text := strings.TrimSpace(line)
		if session.transform.Segment != "" {
			transform.observe(text)
		}
		rewrite := func(reference string, key bool, contentType string) string {
			if strings.HasPrefix(reference, "data:") {
				return reference
			}
			if baseErr != nil {
				return ""
			}
			relative, err := url.Parse(reference)
			if err != nil {
				return ""
			}
			address := parsedBase.ResolveReference(relative).String()
			if !IsProviderHTTPMediaURL(address) {
				return ""
			}
			kind := "segment"
			switch contentType {
			case "application/vnd.apple.mpegurl":
				kind = "child_playlist"
			case "application/octet-stream":
				kind = "key"
			case "video/mp4":
				kind = "map"
			}
			asset := nativeStreamAsset{kind: kind, address: address, contentType: contentType}
			if kind == "segment" || kind == "map" {
				asset.playlistVersion = playlistVersion
			}
			if key && len(session.key) == 16 {
				asset.data = append([]byte{}, session.key...)
				asset.contentType = "application/octet-stream"
			}
			if kind == "child_playlist" {
				asset.transform = session.transform.Playlist
			} else if kind == "segment" && !strings.HasPrefix(text, "#") {
				asset.transform = transform.segmentRule(session.transform.Segment, reference)
				if asset.transform != "" {
					asset.contentType = "video/mp2t"
				}
			}
			return stream.nativeAsset(token, session, asset)
		}
		if text != "" && !strings.HasPrefix(text, "#") {
			contentType := ""
			if nextPlaylist {
				contentType = "application/vnd.apple.mpegurl"
			}
			line = rewrite(text, false, contentType)
			nextPlaylist = false
			if line == "" {
				return "", errors.New("播放列表中的媒体地址无效")
			}
		} else if strings.Contains(text, "URI=") {
			invalid := false
			line = nativePlaylistURI.ReplaceAllStringFunc(line, func(match string) string {
				reference := nativePlaylistURI.FindStringSubmatch(match)[1]
				key := strings.HasPrefix(text, "#EXT-X-KEY:") || strings.HasPrefix(text, "#EXT-X-SESSION-KEY:")
				contentType := ""
				switch {
				case key:
					contentType = "application/octet-stream"
				case strings.HasPrefix(text, "#EXT-X-MAP:"):
					contentType = "video/mp4"
				case strings.HasPrefix(text, "#EXT-X-MEDIA:"), strings.HasPrefix(text, "#EXT-X-I-FRAME-STREAM-INF:"), strings.HasPrefix(text, "#EXT-X-RENDITION-REPORT:"):
					contentType = "application/vnd.apple.mpegurl"
				}
				updated := rewrite(reference, key, contentType)
				if updated == "" {
					invalid = true
				}
				return "URI=\"" + updated + "\""
			})
			if invalid {
				return "", errors.New("播放列表中的附属地址无效")
			}
		}
		if strings.HasPrefix(text, "#EXT-X-STREAM-INF:") {
			nextPlaylist = true
		}
		output = append(output, line)
	}
	return strings.Join(output, "\n"), nil
}

func (stream *nativeStreamServer) serveLocalHLSAsset(writer http.ResponseWriter, request *http.Request, session *nativeStreamSession, asset nativeStreamAsset, token string) bool {
	opened, found := session.openHLSPlayback(true, asset.address, asset.cacheKind())
	if !found {
		return false
	}
	defer opened.file.Close()
	if opened.kind == "child_playlist" || opened.kind == "entry_playlist" {
		content, err := readAllLimit(opened.file, 4<<20+1)
		if err != nil || len(content) > 4<<20 {
			http.Error(writer, "播放列表过大或读取失败", http.StatusBadGateway)
			return true
		}
		text := strings.TrimSpace(strings.TrimPrefix(string(content), "\ufeff"))
		if !strings.HasPrefix(text, "#EXTM3U") {
			http.Error(writer, "播放列表无效", http.StatusBadGateway)
			return true
		}
		rewritten, err := stream.nativeRewrite(token, session, text, asset.address)
		if err != nil {
			stream.nativeLog(nativeStreamDiagnostic{session: session.diagnosticID, asset: opened.kind}, "playlist_rewrite", asset.address, "kind="+nativePlaylistKind(text)+" error="+nativeStreamError(err), 0, "")
			http.Error(writer, err.Error(), http.StatusBadGateway)
			return true
		}
		writer.Header().Set("Content-Type", "application/vnd.apple.mpegurl")
		if request.Method == http.MethodGet {
			_, _ = io.WriteString(writer, session.lanPlaylist(request, rewritten))
		}
		return true
	}
	writer.Header().Set("Content-Type", asset.contentType)
	if request.Method == http.MethodGet || request.Method == http.MethodHead {
		http.ServeContent(writer, request, opened.name, opened.media.ModTime, opened.file)
	}
	return true
}

func (stream *nativeStreamServer) nativeServe(writer http.ResponseWriter, request *http.Request) {
	if request.Method != http.MethodGet && request.Method != http.MethodHead {
		writer.WriteHeader(http.StatusMethodNotAllowed)
		return
	}
	parts := strings.Split(strings.Trim(request.URL.Path, "/"), "/")
	if len(parts) != 2 {
		http.NotFound(writer, request)
		return
	}
	stream.mu.Lock()
	session := stream.sessions[parts[0]]
	if session != nil {
		session.lastUsed = time.Now()
	}
	stream.mu.Unlock()
	if session == nil {
		http.Error(writer, "播放已结束", http.StatusGone)
		return
	}
	session.mu.Lock()
	asset, found := session.assets[parts[1]]
	shared := session.sharedMP4
	session.mu.Unlock()
	info := nativeStreamDiagnostic{session: session.diagnosticID, asset: asset.kind}
	if !found {
		stream.nativeLog(info, "asset_missing", "", "", 0, "")
		http.NotFound(writer, request)
		return
	}
	if request.Method == http.MethodGet {
		stream.mu.Lock()
		if stream.sessions[parts[0]] != session {
			stream.mu.Unlock()
			http.Error(writer, "播放已结束", http.StatusGone)
			return
		}
		session.pinned = true
		stream.mu.Unlock()
	}
	ctx, cancel := context.WithCancel(providerMediaContext(withProxySource(request.Context(), session.source), session.credentials))
	defer cancel()
	ctx = context.WithValue(ctx, nativeStreamDiagnosticKey{}, info)
	stop := context.AfterFunc(session.ctx, cancel)
	defer stop()
	writer.Header().Set("Cache-Control", "no-store")
	if len(session.cencKey) > 0 && asset.kind == "media" && (session.cencAuto || request.URL.Query().Get("decrypt") == "1") {
		stream.nativeServeDecrypted(ctx, writer, request, session, asset)
		return
	}
	if asset.kind == "media" && asset.localFile == "" {
		if file, media := session.openCompletedPlayback(true); file != nil {
			defer file.Close()
			session.detachSharedMP4()
			writer.Header().Set("Content-Type", "video/mp4")
			if media.ETag != "" {
				writer.Header().Set("ETag", media.ETag)
			}
			http.ServeContent(writer, request, parts[1], time.Time{}, file)
			return
		}
	}
	if asset.kind != "media" && stream.serveLocalHLSAsset(writer, request, session, asset, parts[0]) {
		return
	}
	if shared != nil && asset.kind == "media" {
		if shared.serve(ctx, writer, request, session) {
			return
		}
		if shared.stale() {
			session.invalidate(asset.address)
			asset.data = nil
		}
	}
	if asset.warmVideo.id != "" && len(asset.data) > 0 && !stream.warmVideoCurrent(ctx, session, asset) {
		session.invalidate(asset.address)
		asset.data = nil
	}
	if len(asset.data) > 0 && asset.total > int64(len(asset.data)) {
		if stream.nativeServePrefix(ctx, writer, request, session, asset) {
			stream.recordWarmMediaHit(request, session, asset, "prefix")
			return
		}
		asset.data = nil
	}
	if len(asset.data) > 0 {
		if strings.Contains(asset.contentType, "mpegurl") {
			session.observeHLSRemote(asset.address, asset.data)
			body, err := stream.nativeRewrite(parts[0], session, string(asset.data), asset.address)
			if err != nil {
				stream.nativeLog(info, "playlist_rewrite", asset.address, "kind="+nativePlaylistKind(string(asset.data))+" error="+nativeStreamError(err), 0, "")
				http.Error(writer, err.Error(), http.StatusBadGateway)
				return
			}
			writer.Header().Set("Content-Type", "application/vnd.apple.mpegurl")
			if request.Method == http.MethodGet {
				_, _ = io.WriteString(writer, session.lanPlaylist(request, body))
			}
		} else {
			writer.Header().Set("Content-Type", asset.contentType)
			if asset.etag != "" {
				writer.Header().Set("ETag", asset.etag)
			}
			if asset.kind == "media" {
				session.observePlaybackVersion(nativePlaybackMediaVersion{asset.etag, int64(len(asset.data))})
			}
			content := bytes.NewReader(asset.data)
			http.ServeContent(writer, request, parts[1], time.Time{}, content)
			if content.Len() < len(asset.data) {
				stream.recordWarmMediaHit(request, session, asset, "complete")
			}
		}
		return
	}
	if asset.transform != "" {
		stream.serveTransformedHLS(ctx, writer, request, parts[0], session, asset, info)
		return
	}
	upstream, err := http.NewRequestWithContext(ctx, request.Method, asset.address, nil)
	if err != nil {
		http.Error(writer, "媒体地址无效", http.StatusBadGateway)
		return
	}
	upstream.Header.Set("User-Agent", UserAgent)
	upstream.Header.Set("Referer", session.referer)
	for _, name := range []string{"Range", "If-Range"} {
		if value := request.Header.Get(name); value != "" {
			upstream.Header.Set(name, value)
		}
	}
	var observed func(*http.Response)
	if asset.kind == "media" {
		observed = session.observeRemotePlayback()
	}
	var releaseHLS func()
	if asset.kind == "child_playlist" || asset.kind == "entry_playlist" {
		releaseHLS = session.observeHLSRemoteStart()
	}
	response, err := stream.nativeVideoRequest(upstream, &session.videoCache, asset)
	if observed != nil {
		observed(response)
	}
	if releaseHLS != nil {
		releaseHLS()
	}
	if err != nil {
		http.Error(writer, "读取媒体失败，请重试", http.StatusBadGateway)
		return
	}
	defer response.Body.Close()
	if response.StatusCode != http.StatusOK && response.StatusCode != http.StatusPartialContent {
		body, _ := io.ReadAll(io.LimitReader(response.Body, 64<<10))
		err := stream.downloader.catalogResponseError(upstream, response, body)
		http.Error(writer, err.Error(), response.StatusCode)
		return
	}
	contentType := strings.ToLower(response.Header.Get("Content-Type"))
	finalURL := upstream.URL
	if response.Request != nil && response.Request.URL != nil {
		finalURL = response.Request.URL
	}
	contentIsMP4 := strings.Contains(contentType, "video/mp4")
	playlist := strings.Contains(contentType, "mpegurl") ||
		(strings.HasSuffix(strings.ToLower(finalURL.Path), ".m3u8") && !contentIsMP4)
	reader := bufio.NewReader(response.Body)
	if request.Method == http.MethodGet {
		peek, _ := reader.Peek(512)
		bodyIsPlaylist := strings.HasPrefix(strings.TrimSpace(strings.TrimPrefix(string(peek), "\ufeff")), "#EXTM3U")
		if bodyIsPlaylist {
			playlist = true
		} else if contentIsMP4 {
			playlist = false
		}
	}
	if playlist && request.Method == http.MethodHead {
		writer.Header().Set("Content-Type", "application/vnd.apple.mpegurl")
		writer.WriteHeader(http.StatusOK)
		return
	}
	if playlist && request.Method == http.MethodGet {
		body, err := io.ReadAll(io.LimitReader(reader, 4<<20+1))
		if err != nil || len(body) > 4<<20 {
			stream.nativeLogError(info, "playlist_read_failed", finalURL.String(), err, contentType)
			http.Error(writer, "播放列表过大或读取失败", http.StatusBadGateway)
			return
		}
		text := strings.TrimSpace(strings.TrimPrefix(string(body), "\ufeff"))
		if !strings.HasPrefix(text, "#EXTM3U") {
			stream.nativeLog(info, "playlist_invalid", finalURL.String(), "", 0, contentType)
			http.Error(writer, "播放列表无效", http.StatusBadGateway)
			return
		}
		session.observeHLSRemote(finalURL.String(), body)
		rewritten, err := stream.nativeRewrite(parts[0], session, text, finalURL.String())
		if err != nil {
			stream.nativeLog(info, "playlist_rewrite", finalURL.String(), "kind="+nativePlaylistKind(text)+" error="+nativeStreamError(err), 0, contentType)
			http.Error(writer, err.Error(), http.StatusBadGateway)
			return
		}
		writer.Header().Set("Content-Type", "application/vnd.apple.mpegurl")
		_, _ = io.WriteString(writer, session.lanPlaylist(request, rewritten))
		return
	}
	for _, name := range []string{"Content-Type", "Content-Length", "Content-Range", "Accept-Ranges", "ETag", "Last-Modified"} {
		if value := response.Header.Get(name); value != "" {
			writer.Header().Set(name, value)
		}
	}
	writer.WriteHeader(response.StatusCode)
	if request.Method == http.MethodGet {
		buf := getStreamCopyBuffer()
		defer putStreamCopyBuffer(buf)
		_, _ = io.CopyBuffer(streamWriterOnly{writer}, streamReaderOnly{reader}, buf[:])
	}
}
