package core

import (
	"context"
	"encoding/binary"
	"errors"
	"fmt"
	"io"
	"net/http"
	"path"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"
)

const (
	nativeSharedBlockSize = int64(1 << 20)
	nativeSharedProbeTime = 1500 * time.Millisecond
)

var errSharedMediaChanged = errors.New("媒体资源已变化，请重试播放或继续下载")

type nativeCachedBytes struct {
	Start        int64 `json:"start"`
	EndExclusive int64 `json:"endExclusive"`
}

type nativePlaybackCacheStatus struct {
	Mode       string              `json:"mode"`
	Reason     string              `json:"reason,omitempty"`
	TotalBytes int64               `json:"totalBytes,omitempty"`
	Ranges     []nativeCachedBytes `json:"ranges"`
}

type nativeSharedBlock struct {
	done chan struct{}
	err  error
	data []byte
}

type nativeSharedMP4 struct {
	video   *nativeSessionVideoCache
	stream  *nativeStreamServer
	address string
	referer string
	ctx     context.Context
	cancel  context.CancelFunc
	ready   chan struct{}
	slots   chan struct{}

	mu         sync.Mutex
	refs       int
	onReleased func()
	reason     string
	first      []byte
	total      int64
	prefix     int64
	header     http.Header
	origin     string
	blocks     map[int64]*nativeSharedBlock
}

func (engine *nativeEngine) nativeSharedPlaybackSession(token string) (nativePlaybackChoice, *nativeStreamServer, *nativeStreamSession, bool) {
	engine.mu.Lock()
	choice, found := engine.playbacks[token]
	stream := engine.stream
	engine.mu.Unlock()
	if stream == nil || choice.streamSession == "" {
		return choice, stream, nil, found
	}
	stream.mu.Lock()
	session := stream.sessions[choice.streamSession]
	stream.mu.Unlock()
	return choice, stream, session, found && session != nil
}

func (engine *nativeEngine) nativePlaybackCacheStatus(token string) (nativePlaybackCacheStatus, error) {
	choice, _, session, found := engine.nativeSharedPlaybackSession(token)
	status := nativePlaybackCacheStatus{Mode: "legacy", Reason: "cache-not-started", Ranges: []nativeCachedBytes{}}
	if !found {
		return status, errNativePlaybackExpired
	}
	if choice.index < 0 || choice.index >= len(choice.media) {
		status.Reason = "local-playback"
		return status, nil
	}
	if session != nil && nativePlaybackMediaHLS(choice.media[choice.index]) {
		session.mu.Lock()
		hls := session.hlsPlayback
		session.mu.Unlock()
		if hls.downloads != nil {
			if record, found := hls.hlsStatus(); found {
				total := int64(0)
				for _, asset := range record.Assets {
					total += asset.Size
				}
				status.Mode, status.Reason, status.TotalBytes = "complete-hls", "", total
				status.Ranges = append(status.Ranges, nativeCachedBytes{Start: 0, EndExclusive: total})
				return status, nil
			}
		}
		status.Reason = "hls-original-pipeline"
		return status, nil
	}
	if reason := nativeSharedMP4Exclusion(choice.media[choice.index]); reason != "" {
		status.Reason = reason
		return status, nil
	}
	if session != nil {
		if file, media := session.openCompletedPlayback(false); file != nil {
			_ = file.Close()
			status.Mode, status.Reason, status.TotalBytes = "complete-mp4", "", media.Size
			status.Ranges = append(status.Ranges, nativeCachedBytes{Start: 0, EndExclusive: media.Size})
			return status, nil
		}
		session.mu.Lock()
		shared := session.sharedMP4
		session.mu.Unlock()
		if shared != nil {
			return shared.status(), nil
		}
	}
	return status, nil
}

func nativeSharedMP4Exclusion(media ProviderMedia) string {
	if len(media.CENCKey) != 0 {
		return "encrypted-mp4"
	}
	if len(media.HLSKey) != 0 {
		return "encrypted-hls"
	}
	if nativePlaybackMediaHLS(media) {
		return "hls-original-pipeline"
	}
	return ""
}

type nativeSharedMediaKey struct {
	id, address, referer string
	quality              int
	hasCredentials       bool
	credentials          MediaCredentials
}

func nativeSharedKey(id string, media ProviderMedia) nativeSharedMediaKey {
	key := nativeSharedMediaKey{id: id, address: media.URL, referer: media.Referer, quality: media.Quality}
	if media.Credentials != nil {
		key.hasCredentials, key.credentials = true, *media.Credentials
	}
	return key
}

func (engine *nativeEngine) nativeAttachSharedMP4(stream *nativeStreamServer, session *nativeStreamSession, id string, media ProviderMedia) {
	session.mu.Lock()
	defer session.mu.Unlock()
	if session.ctx.Err() != nil || session.sharedMP4 != nil {
		return
	}
	_, assetID := path.Split(session.entry)
	asset, ok := session.assets[assetID]
	if !ok || asset.kind != "media" || asset.localFile != "" {
		return
	}
	parent := providerMediaContext(withProxySource(context.Background(), session.source), session.credentials)
	parent = context.WithValue(parent, nativeStreamDiagnosticKey{}, nativeStreamDiagnostic{session: session.diagnosticID, asset: asset.kind})
	ctx, cancel := context.WithCancel(parent)
	shared := &nativeSharedMP4{
		video:  &session.videoCache,
		stream: stream, address: media.URL, referer: session.referer, ctx: ctx, cancel: cancel,
		ready: make(chan struct{}), slots: make(chan struct{}, 4), refs: 1,
		blocks: make(map[int64]*nativeSharedBlock),
	}
	key := nativeSharedKey(id, media)
	shared.onReleased = func() { engine.playbackRanges.CompareAndDelete(key, shared) }
	engine.playbackRanges.Store(key, shared)
	session.sharedMP4 = shared
	go shared.probe(asset)
}

func (session *nativeStreamSession) detachSharedMP4() {
	session.mu.Lock()
	shared := session.sharedMP4
	session.sharedMP4 = nil
	session.mu.Unlock()
	if shared != nil {
		shared.release()
	}
}

func (shared *nativeSharedMP4) acquire() bool {
	shared.mu.Lock()
	defer shared.mu.Unlock()
	if shared.refs == 0 {
		return false
	}
	shared.refs++
	return true
}

func (shared *nativeSharedMP4) release() {
	shared.mu.Lock()
	defer shared.mu.Unlock()
	shared.refs--
	if shared.refs != 0 {
		return
	}
	shared.cancel()
	if shared.onReleased != nil {
		shared.onReleased()
	}
	shared.first = nil
}

func (shared *nativeSharedMP4) status() nativePlaybackCacheStatus {
	shared.mu.Lock()
	defer shared.mu.Unlock()
	status := nativePlaybackCacheStatus{Mode: "probing", Ranges: []nativeCachedBytes{}}
	if shared.reason != "" {
		status.Mode, status.Reason = "legacy", shared.reason
		return status
	}
	if shared.first == nil {
		return status
	}
	status.Mode, status.TotalBytes = "shared-mp4", shared.total
	if shared.stream.videoDisk == nil {
		status.Ranges = append(status.Ranges, nativeCachedBytes{0, shared.prefix})
		return status
	}
	key := shared.video.assetKey(nativeStreamAsset{address: shared.address, kind: "media"})
	if _, enabled, _ := shared.stream.videoDisk.start(key); !enabled {
		status.Ranges = append(status.Ranges, nativeCachedBytes{0, shared.prefix})
		return status
	}
	version := shared.video.current(key)
	if !shared.matches(version) || time.Now().After(version.validUntil) {
		return status
	}
	status.Ranges = append(status.Ranges, nativeCachedBytes{0, shared.prefix})
	ranges := shared.stream.videoDisk.ranges(key, version.id)
	sort.Slice(ranges, func(i, j int) bool { return ranges[i].Start < ranges[j].Start })
	for _, part := range ranges {
		last := &status.Ranges[len(status.Ranges)-1]
		if last.EndExclusive >= part.Start {
			last.EndExclusive = max(last.EndExclusive, part.EndExclusive)
		} else {
			status.Ranges = append(status.Ranges, part)
		}
	}
	return status
}

func (shared *nativeSharedMP4) probe(asset nativeStreamAsset) {
	defer close(shared.ready)
	ctx, cancel := context.WithTimeout(shared.ctx, nativeSharedProbeTime)
	defer cancel()
	reason := shared.probePrefix(ctx, &asset)
	if reason == "" {
		reason = nativeSharedMP4Layout(asset.data, asset.total)
	}
	shared.mu.Lock()
	defer shared.mu.Unlock()
	if shared.refs == 0 || shared.reason != "" {
		return
	}
	if reason != "" {
		shared.reason = reason
		return
	}
	shared.first, shared.total, shared.prefix = asset.data, asset.total, int64(len(asset.data))
	shared.origin = asset.address
	if asset.warmVideo.url != nil {
		shared.origin = asset.warmVideo.url.String()
	}
	shared.header = http.Header{"Content-Type": {"video/mp4"}}
	shared.header.Set("ETag", asset.etag)
	if asset.modified != "" {
		shared.header.Set("Last-Modified", asset.modified)
	}
}

func (shared *nativeSharedMP4) probePrefix(ctx context.Context, asset *nativeStreamAsset) string {
	if strings.Contains(strings.ToLower(asset.contentType), "mpegurl") {
		return "hls-original-pipeline"
	}
	if len(asset.data) > 0 && asset.total > int64(len(asset.data)) && nativeStrongETag(asset.etag) {
		return ""
	}
	if nativeWarmAssetComplete(*asset) && nativeStrongETag(asset.etag) {
		return ""
	}
	response, err := shared.request(ctx, 0, nativeSharedBlockSize-1, "")
	if err != nil {
		return "range-probe-failed"
	}
	defer response.Body.Close()
	if strings.Contains(strings.ToLower(response.Header.Get("Content-Type")), "mpegurl") {
		return "hls-original-pipeline"
	}
	start, end, total, valid := nativeContentRange(response.Header.Get("Content-Range"))
	if response.StatusCode != http.StatusPartialContent || !valid || start != 0 || end != min(total, nativeSharedBlockSize)-1 || !nativeIdentityResponse(response) {
		return "range-not-supported"
	}
	etag := response.Header.Get("ETag")
	if !nativeStrongETag(etag) {
		return "stable-etag-required"
	}
	body, err := nativeReadSharedResponse(response, end+1)
	if err != nil {
		return "range-probe-failed"
	}
	asset.data, asset.total, asset.etag, asset.modified = body, total, etag, response.Header.Get("Last-Modified")
	asset.address = response.Request.URL.String()
	return ""
}

func nativeStrongETag(value string) bool {
	if len(value) < 2 || value[0] != '"' || value[len(value)-1] != '"' {
		return false
	}
	for i := 1; i < len(value)-1; i++ {
		if value[i] < 0x21 || value[i] == '"' || value[i] == 0x7f {
			return false
		}
	}
	return true
}

func nativeIdentityResponse(response *http.Response) bool {
	encoding := response.Header.Get("Content-Encoding")
	return !response.Uncompressed && (encoding == "" || strings.EqualFold(encoding, "identity"))
}

func nativeReadSharedResponse(response *http.Response, expected int64) ([]byte, error) {
	if response.ContentLength >= 0 && response.ContentLength != expected {
		return nil, io.ErrUnexpectedEOF
	}
	body, err := io.ReadAll(io.LimitReader(response.Body, expected+1))
	if err == nil && int64(len(body)) != expected {
		err = io.ErrUnexpectedEOF
	}
	return body, err
}

func nativeSharedMP4Layout(data []byte, total int64) string {
	if strings.HasPrefix(nativeHLSText(data[:min(len(data), 512)]), "#EXTM3U") {
		return "hls-original-pipeline"
	}
	var hasMovie bool
	for start := 0; start+8 <= len(data); {
		kind := string(data[start+4 : start+8])
		size, header := uint64(binary.BigEndian.Uint32(data[start:])), 8
		if start == 0 && kind != "ftyp" {
			return "unsupported-media-format"
		}
		if size == 1 && start+16 <= len(data) {
			size, header = binary.BigEndian.Uint64(data[start+8:]), 16
		} else if size == 0 && kind == "mdat" {
			size = uint64(total - int64(start))
		}
		if size < uint64(header) || size > uint64(total-int64(start)) {
			return "unsupported-mp4-layout"
		}
		if kind == "mdat" {
			if hasMovie && size > uint64(header) {
				return ""
			}
			return "mp4-tail-moov"
		}
		if size > uint64(len(data)-start) {
			break
		}
		end := start + int(size)
		switch kind {
		case "moof", "pssh":
			return "unsupported-mp4-layout"
		case "moov":
			if reason := nativeSharedMovieTracks(data, start+header, end); reason != "" {
				return reason
			}
			hasMovie = true
		}
		start = end
	}
	return "mp4-header-not-in-probe"
}

func nativeSharedMovieTracks(data []byte, start, end int) string {
	boxes, err := mp4Boxes(data, start, end)
	if err != nil {
		return "unsupported-mp4-layout"
	}
	tracks := 0
	for _, box := range boxes {
		switch box.kind {
		case "mvex":
			return "fragmented-mp4"
		case "pssh":
			return "encrypted-mp4"
		case "trak":
			tracks++
			for _, name := range []string{"mdia", "minf", "stbl", "stsd"} {
				child, ok := mp4Child(data, box.body, box.end, name)
				if !ok {
					return "unsupported-mp4-layout"
				}
				box = child
			}
			if box.end-box.body < 8 {
				return "unsupported-mp4-layout"
			}
			entries, err := mp4Boxes(data, box.body+8, box.end)
			if err != nil || len(entries) == 0 || uint32(len(entries)) != binary.BigEndian.Uint32(data[box.body+4:]) {
				return "unsupported-mp4-layout"
			}
			for _, entry := range entries {
				if strings.HasPrefix(entry.kind, "enc") || entry.kind == "drmi" || entry.kind == "drms" {
					return "encrypted-mp4"
				}
			}
		}
	}
	if tracks == 0 {
		return "unsupported-mp4-layout"
	}
	return ""
}

func (shared *nativeSharedMP4) request(ctx context.Context, start, end int64, etag string) (*http.Response, error) {
	request, err := http.NewRequestWithContext(ctx, http.MethodGet, shared.address, nil)
	if err != nil {
		return nil, err
	}
	request.Header.Set("User-Agent", UserAgent)
	request.Header.Set("Referer", shared.referer)
	request.Header.Set("Accept-Encoding", "identity")
	request.Header.Set("Range", fmt.Sprintf("bytes=%d-%d", start, end))
	if etag != "" {
		request.Header.Set("If-Range", etag)
	}
	return shared.stream.nativeVideoRequest(request, shared.video, nativeStreamAsset{address: shared.address, kind: "media"})
}

func (shared *nativeSharedMP4) wait(ctx context.Context) bool {
	timer := time.NewTimer(nativeSharedProbeTime + 100*time.Millisecond)
	defer timer.Stop()
	select {
	case <-ctx.Done():
		return false
	case <-timer.C:
		shared.mu.Lock()
		if shared.first == nil && shared.reason == "" {
			shared.reason = "range-probe-timeout"
		}
		shared.mu.Unlock()
	case <-shared.ready:
	}
	shared.mu.Lock()
	defer shared.mu.Unlock()
	return shared.first != nil && shared.reason == ""
}

func (shared *nativeSharedMP4) stale() bool {
	shared.mu.Lock()
	defer shared.mu.Unlock()
	return shared.reason == "media-version-changed"
}

func (shared *nativeSharedMP4) matches(version nativeVideoVersion) bool {
	return version.url != nil && version.url.String() == shared.origin &&
		version.etag == shared.header.Get("ETag") && version.total == shared.total
}

func (shared *nativeSharedMP4) verifyVersion(ctx context.Context) bool {
	if nativeVideoCredentialsExpired(shared.ctx) {
		return false
	}
	if shared.stream.videoDisk == nil || shared.video.scope == "" {
		return true
	}
	key := shared.video.assetKey(nativeStreamAsset{address: shared.address, kind: "media"})
	if _, enabled, _ := shared.stream.videoDisk.start(key); !enabled {
		return true
	}
	version := shared.video.current(key)
	if version.id == "" || time.Now().After(version.validUntil) {
		probeCtx, cancel := context.WithCancel(shared.ctx)
		defer cancel()
		stop := context.AfterFunc(ctx, cancel)
		defer stop()
		version = shared.stream.validateVideoVersion(probeCtx, shared.video, key, shared.address, shared.referer)
	}
	shared.mu.Lock()
	defer shared.mu.Unlock()
	if shared.matches(version) {
		return shared.reason == ""
	}
	if ctx.Err() == nil {
		shared.reason = "media-version-changed"
	}
	return false
}

func (shared *nativeSharedMP4) serve(ctx context.Context, writer http.ResponseWriter, request *http.Request, session *nativeStreamSession) bool {
	if !shared.acquire() {
		return false
	}
	defer shared.release()
	if !shared.wait(ctx) || !shared.verifyVersion(ctx) {
		return false
	}
	version := nativePlaybackMediaVersion{shared.header.Get("ETag"), shared.total}
	session.mu.Lock()
	compatible := session.mediaPending == 0 && (!session.mediaObserved || session.mediaVersion == version)
	if compatible {
		session.markPlaybackVersionLocked(version)
	}
	session.mu.Unlock()
	if !compatible {
		return false
	}
	copyHeader(writer.Header(), shared.header)
	modified, _ := http.ParseTime(shared.header.Get("Last-Modified"))
	reader := &nativeSharedReader{ctx: ctx, shared: shared}
	http.ServeContent(writer, request, "media.mp4", modified, io.NewSectionReader(reader, 0, shared.total))
	return true
}

func copyHeader(dst, src http.Header) {
	for name, values := range src {
		for _, value := range values {
			dst.Add(name, value)
		}
	}
}

type nativeSharedReader struct {
	ctx    context.Context
	shared *nativeSharedMP4
	mu     sync.Mutex
	start  int64
	data   []byte
}

func (reader *nativeSharedReader) ReadAt(buffer []byte, offset int64) (int, error) {
	reader.mu.Lock()
	defer reader.mu.Unlock()
	shared := reader.shared
	n := 0
	for len(buffer) > 0 {
		if offset < 0 || offset >= shared.total {
			return n, io.EOF
		}
		if err := reader.ctx.Err(); err != nil {
			return n, err
		}
		shared.mu.Lock()
		if shared.reason != "" || shared.first == nil {
			shared.mu.Unlock()
			return n, errSharedMediaChanged
		}
		if offset < shared.prefix {
			reader.start, reader.data = 0, shared.first
			shared.mu.Unlock()
		} else {
			start := shared.prefix + (offset-shared.prefix)/nativeSharedBlockSize*nativeSharedBlockSize
			if reader.start == start && reader.data != nil {
				shared.mu.Unlock()
			} else {
				block := shared.blocks[start]
				if block == nil {
					block = &nativeSharedBlock{done: make(chan struct{})}
					shared.blocks[start] = block
					go shared.fetchBlock(block, start, min(start+nativeSharedBlockSize, shared.total))
				}
				shared.mu.Unlock()
				select {
				case <-reader.ctx.Done():
					return n, reader.ctx.Err()
				case <-block.done:
					if block.err != nil {
						return n, block.err
					}
					reader.start, reader.data = start, block.data
				}
			}
		}
		read := copy(buffer, reader.data[offset-reader.start:])
		n += read
		buffer, offset = buffer[read:], offset+int64(read)
	}
	return n, nil
}

func (shared *nativeSharedMP4) fetchBlock(block *nativeSharedBlock, start, end int64) {
	body, err := shared.readBlock(start, end)
	shared.mu.Lock()
	defer shared.mu.Unlock()
	defer close(block.done)
	delete(shared.blocks, start)
	if errors.Is(err, errSharedMediaChanged) {
		shared.reason = "media-version-changed"
	}
	if err == nil && (shared.first == nil || shared.reason != "") {
		err = errSharedMediaChanged
	}
	block.data, block.err = body, err
}

func (shared *nativeSharedMP4) readBlock(start, end int64) ([]byte, error) {
	ctx, cancel := context.WithTimeout(shared.ctx, 30*time.Second)
	defer cancel()
	select {
	case shared.slots <- struct{}{}:
		defer func() { <-shared.slots }()
	case <-ctx.Done():
		return nil, ctx.Err()
	}
	etag := shared.header.Get("ETag")
	response, err := shared.request(ctx, start, end-1, etag)
	if err != nil {
		return nil, err
	}
	defer response.Body.Close()
	if response.StatusCode != http.StatusOK && response.StatusCode != http.StatusPartialContent && response.StatusCode != http.StatusRequestedRangeNotSatisfiable {
		return nil, nativeDownloadError(response.StatusCode)
	}
	first, last, total, valid := nativeContentRange(response.Header.Get("Content-Range"))
	if !valid || response.StatusCode != http.StatusPartialContent || first != start || last != end-1 || total != shared.total ||
		response.Header.Get("ETag") != etag || !nativeIdentityResponse(response) || response.Request.URL.String() != shared.origin {
		return nil, errSharedMediaChanged
	}
	return nativeReadSharedResponse(response, end-start)
}

type nativeSharedMP4Hold struct {
	shared *nativeSharedMP4
}

func (engine *nativeEngine) holdSharedMP4(key nativeSharedMediaKey) {
	value, found := engine.playbackRanges.Load(key)
	if !found {
		return
	}
	shared := value.(*nativeSharedMP4)
	if !shared.acquire() {
		return
	}
	hold := &nativeSharedMP4Hold{shared: shared}
	if _, exists := engine.playbackRangeHolds.LoadOrStore(key, hold); exists {
		shared.release()
		return
	}
	time.AfterFunc(5*time.Minute, func() {
		if engine.playbackRangeHolds.CompareAndDelete(key, hold) {
			shared.release()
		}
	})
}

func (engine *nativeEngine) endSharedMP4Hold(key nativeSharedMediaKey) {
	if value, found := engine.playbackRangeHolds.LoadAndDelete(key); found {
		value.(*nativeSharedMP4Hold).shared.release()
	}
}

type nativePlaybackDownloadKey struct{}

func (manager *nativeDownloads) openNativePlaybackDownload(ctx context.Context, job nativeDownloadJob, media ProviderMedia) (context.Context, func()) {
	if manager.engine == nil || nativeSharedMP4Exclusion(media) != "" {
		return ctx, func() {}
	}
	key := nativeSharedKey(job.ID, media)
	value, found := manager.engine.playbackRanges.Load(key)
	if !found {
		return ctx, func() {}
	}
	shared := value.(*nativeSharedMP4)
	if !shared.acquire() {
		return ctx, func() {}
	}
	if !shared.wait(ctx) || !shared.verifyVersion(ctx) {
		shared.release()
		return ctx, func() {}
	}
	manager.engine.endSharedMP4Hold(key)
	return context.WithValue(ctx, nativePlaybackDownloadKey{}, shared), shared.release
}

func (manager *nativeDownloads) nativePlaybackDownloadRequest(request *http.Request, client *http.Client) (*http.Response, error) {
	shared, _ := request.Context().Value(nativePlaybackDownloadKey{}).(*nativeSharedMP4)
	if shared == nil {
		return manager.engine.downloader.doMediaRequestWithClient(request, client)
	}
	value, set := strings.CutPrefix(request.Header.Get("Range"), "bytes=")
	left, right, divided := strings.Cut(value, "-")
	start, startErr := strconv.ParseInt(left, 10, 64)
	end, endErr := strconv.ParseInt(right, 10, 64)
	if !set || !divided || startErr != nil || endErr != nil || start < 0 || end < start || end >= shared.total {
		return nil, errSharedMediaChanged
	}
	shared.mu.Lock()
	valid := shared.reason == "" && shared.first != nil
	shared.mu.Unlock()
	if !valid || !shared.verifyVersion(request.Context()) {
		return nil, errSharedMediaChanged
	}
	header := shared.header.Clone()
	if validator := request.Header.Get("If-Range"); validator != "" && validator != header.Get("ETag") {
		return nil, errSharedMediaChanged
	}
	size := end - start + 1
	header.Set("Content-Range", fmt.Sprintf("bytes %d-%d/%d", start, end, shared.total))
	header.Set("Content-Length", strconv.FormatInt(size, 10))
	reader := &nativeSharedReader{ctx: request.Context(), shared: shared}
	return &http.Response{StatusCode: http.StatusPartialContent, Header: header, ContentLength: size, Body: io.NopCloser(io.NewSectionReader(reader, start, size)), Request: request}, nil
}
