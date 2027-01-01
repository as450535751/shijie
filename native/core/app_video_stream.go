package core

import (
	"bytes"
	"context"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

type nativeSessionVideoCache struct {
	scope    string
	sequence atomic.Uint64
	mu       sync.Mutex
	known    map[string]nativeVideoVersion
	busy     map[string]chan struct{}
}

type nativeVideoVersion struct {
	id, etag   string
	total      int64
	header     http.Header
	url        *url.URL
	sequence   uint64
	validUntil time.Time
	ranges     bool
}

func (session *nativeSessionVideoCache) acquire(ctx context.Context, asset, requested string) (nativeVideoVersion, func(), error) {
	key := asset + ":" + requested
	for {
		session.mu.Lock()
		if session.busy == nil {
			session.busy = make(map[string]chan struct{})
		}
		wait := session.busy[key]
		if wait == nil {
			session.busy[key] = make(chan struct{})
			known := session.known[asset]
			session.mu.Unlock()
			return known, sync.OnceFunc(func() {
				session.mu.Lock()
				close(session.busy[key])
				delete(session.busy, key)
				session.mu.Unlock()
			}), nil
		}
		session.mu.Unlock()
		select {
		case <-ctx.Done():
			return nativeVideoVersion{}, nil, ctx.Err()
		case <-wait:
		}
	}
}

func (session *nativeSessionVideoCache) current(asset string) nativeVideoVersion {
	session.mu.Lock()
	defer session.mu.Unlock()
	return session.known[asset]
}

func (session *nativeSessionVideoCache) observe(asset string, started uint64, version nativeVideoVersion) nativeVideoVersion {
	session.mu.Lock()
	defer session.mu.Unlock()
	if current := session.known[asset]; started < current.sequence {
		return current
	}
	if session.known == nil {
		session.known = make(map[string]nativeVideoVersion)
	}
	version.sequence = started
	session.known[asset] = version
	return version
}

func (session *nativeSessionVideoCache) assetKey(asset nativeStreamAsset) string {
	return nativeVideoCacheKey(session.scope, asset.kind, asset.address, asset.playlistVersion)
}

func (asset nativeStreamAsset) cacheableVideoSegment() bool {
	return (asset.kind == "segment" || asset.kind == "map") && asset.playlistVersion != ""
}

func nativeVideoCredentialsExpired(ctx context.Context) bool {
	credentials, _ := ctx.Value(MediaCredentialsKey{}).(*MediaCredentials)
	return credentials != nil && !credentials.Expires.IsZero() && !time.Now().Before(credentials.Expires)
}

func nativeVideoResponse(response *http.Response, segment bool) (nativeVideoVersion, int64) {
	if !nativeIdentityResponse(response) || response.Request == nil || response.Request.URL == nil ||
		response.Header.Get("Set-Cookie") != "" || strings.Contains(response.Header.Get("Vary"), "*") {
		return nativeVideoVersion{}, 0
	}
	freshness := time.Minute
	for _, field := range response.Header.Values("Cache-Control") {
		for _, directive := range strings.Split(field, ",") {
			name, value, _ := strings.Cut(strings.ToLower(strings.TrimSpace(directive)), "=")
			switch name {
			case "no-store", "no-cache":
				return nativeVideoVersion{}, 0
			case "max-age":
				seconds, err := strconv.ParseInt(strings.Trim(value, `"`), 10, 64)
				if err != nil || seconds <= 0 {
					return nativeVideoVersion{}, 0
				}
				freshness = min(freshness, time.Duration(min(seconds, 60))*time.Second)
			}
		}
	}
	contentType := strings.ToLower(response.Header.Get("Content-Type"))
	if strings.Contains(contentType, "mpegurl") || strings.Contains(contentType, "html") ||
		strings.Contains(contentType, "json") || strings.HasSuffix(strings.ToLower(response.Request.URL.Path), ".m3u8") {
		return nativeVideoVersion{}, 0
	}
	tag := response.Header.Get("ETag")
	if response.ContentLength <= 0 {
		return nativeVideoVersion{}, 0
	}
	id := tag
	if !nativeStrongETag(tag) {
		if !segment || tag != "" || response.StatusCode != http.StatusOK ||
			response.ContentLength > hlsSegmentLimit || response.Request.Method != http.MethodGet {
			return nativeVideoVersion{}, 0
		}
		id = strconv.FormatInt(time.Now().UnixNano(), 10)
	}
	start, total := int64(0), response.ContentLength
	switch response.StatusCode {
	case http.StatusOK:
		if response.Header.Get("Content-Range") != "" {
			return nativeVideoVersion{}, 0
		}
	case http.StatusPartialContent:
		first, last, length, valid := nativeContentRange(response.Header.Get("Content-Range"))
		if !valid || last-first+1 != response.ContentLength {
			return nativeVideoVersion{}, 0
		}
		start, total = first, length
	default:
		return nativeVideoVersion{}, 0
	}
	headers := make(http.Header)
	for _, name := range []string{"ETag", "Content-Type", "Last-Modified"} {
		if value := response.Header.Get(name); value != "" {
			headers.Set(name, value)
		}
	}
	return nativeVideoVersion{
		id: nativeVideoCacheKey(response.Request.URL.String(), id, total),
		ranges: response.StatusCode == http.StatusPartialContent ||
			strings.EqualFold(response.Header.Get("Accept-Ranges"), "bytes"),
		etag: tag, total: total, header: headers, url: response.Request.URL,
		validUntil: time.Now().Add(freshness),
	}, start
}

type nativeVideoRequestState struct {
	stream     *nativeStreamServer
	session    *nativeSessionVideoCache
	asset      string
	segment    bool
	generation uint64
	request    *http.Request
	version    nativeVideoVersion
	release    func()
}

func (stream *nativeStreamServer) nativeVideoRequest(request *http.Request, session *nativeSessionVideoCache, asset nativeStreamAsset) (*http.Response, error) {
	segment := asset.cacheableVideoSegment()
	if stream.videoDisk == nil || session == nil || session.scope == "" ||
		(asset.kind != "media" && !segment) || strings.Contains(request.Header.Get("Range"), ",") ||
		nativeVideoCredentialsExpired(request.Context()) {
		return stream.nativeRequest(request)
	}
	key := session.assetKey(asset)
	generation, enabled, _ := stream.videoDisk.start(key)
	if !enabled {
		return stream.nativeRequest(request)
	}
	request.Header.Set("Accept-Encoding", "identity")
	version, release, err := session.acquire(request.Context(), key, request.Header.Get("Range"))
	if err != nil {
		return nil, err
	}
	state := &nativeVideoRequestState{
		stream: stream, session: session, asset: key, segment: segment, generation: generation,
		request: request, version: version, release: release,
	}
	response, err := state.open()
	if err != nil || response == nil || request.Method != http.MethodGet {
		release()
	} else {
		response.Body = &nativeVideoReadCloser{response.Body, release}
	}
	return response, err
}

func (stream *nativeStreamServer) validateVideoVersion(ctx context.Context, session *nativeSessionVideoCache, key, address, referer string) nativeVideoVersion {
	request, err := http.NewRequestWithContext(ctx, http.MethodHead, address, nil)
	if err != nil {
		return nativeVideoVersion{}
	}
	request.Header.Set("User-Agent", UserAgent)
	request.Header.Set("Referer", referer)
	state := nativeVideoRequestState{stream: stream, session: session, asset: key, request: request}
	return state.validate()
}

func (state *nativeVideoRequestState) validate() nativeVideoVersion {
	ctx, cancel := context.WithTimeout(state.request.Context(), 3*time.Second)
	defer cancel()
	probe := state.request.Clone(ctx)
	probe.Method = http.MethodHead
	probe.Header.Del("Range")
	probe.Header.Del("If-Range")
	probe.Header.Set("Accept-Encoding", "identity")
	started := state.session.sequence.Add(1)
	response, err := state.stream.nativeRequest(probe)
	if err != nil {
		return state.session.observe(state.asset, started, nativeVideoVersion{})
	}
	_ = response.Body.Close()
	version, _ := nativeVideoResponse(response, false)
	return state.session.observe(state.asset, started, version)
}

func (state *nativeVideoRequestState) open() (*http.Response, error) {
	request := state.request
	_, enabled, present := state.stream.videoDisk.start(state.asset)
	if enabled && present && request.Method == http.MethodGet {
		validated := state.version.id == "" || time.Now().After(state.version.validUntil)
		if validated {
			state.version = state.validate()
		}
		if state.version.id != "" {
			if response := state.cachedResponse(validated); response != nil {
				return response, nil
			}
		}
	}
	started := state.session.sequence.Add(1)
	response, err := state.stream.nativeRequest(request)
	if err != nil {
		return nil, err
	}
	version, start := nativeVideoResponse(response, state.segment)
	if version.id != "" && response.StatusCode == http.StatusPartialContent {
		first, last, ok := cencRequestRange(request.Header.Get("Range"), version.total)
		if !ok || first != start || last-start+1 != response.ContentLength {
			version = nativeVideoVersion{}
		}
	}
	if version.etag == "" {
		state.session.observe(state.asset, started, nativeVideoVersion{})
	} else {
		state.session.observe(state.asset, started, version)
	}
	if version.id == "" || request.Method != http.MethodGet {
		state.release()
		return response, nil
	}
	state.version = version
	response.Body = state.record(response, start, started)
	return response, nil
}

func (state *nativeVideoRequestState) cachedResponse(validated bool) *http.Response {
	version, request := state.version, state.request
	if validator := request.Header.Get("If-Range"); validator != "" && validator != version.etag {
		return nil
	}
	value := request.Header.Get("Range")
	start, last, valid := cencRequestRange(value, version.total)
	if !valid {
		return nil
	}
	body := &nativeVideoReader{state: state, offset: start, end: last + 1}
	data, next := state.stream.videoDisk.read(state.asset, version.id, start, body.end)
	if len(data) > 0 {
		if int64(len(data)) < body.end-start {
			if version.etag == "" {
				for cursor := start + int64(len(data)); cursor < body.end; {
					piece, _ := state.stream.videoDisk.read(state.asset, version.id, cursor, body.end)
					if len(piece) == 0 {
						return nil
					}
					data = append(data, piece...)
					cursor += int64(len(piece))
				}
			} else if !state.stream.videoDisk.covers(state.asset, version.id, start, body.end) {
				if !version.ranges {
					return nil
				}
				if !validated {
					current := state.validate()
					if current.id != version.id {
						return nil
					}
				}
			}
		}
		body.current = io.NopCloser(bytes.NewReader(data))
		state.release()
	} else if version.etag == "" || next == body.end || body.openGap(next) != nil {
		return nil
	}
	headers := version.header.Clone()
	headers.Set("Accept-Ranges", "bytes")
	headers.Set("Content-Length", strconv.FormatInt(body.end-start, 10))
	status := http.StatusOK
	if value != "" {
		status = http.StatusPartialContent
		headers.Set("Content-Range", fmt.Sprintf("bytes %d-%d/%d", start, last, version.total))
	}
	origin := request.Clone(request.Context())
	origin.URL = version.url
	return &http.Response{
		StatusCode: status, Request: origin, Header: headers,
		ContentLength: body.end - start, Body: body,
	}
}

type nativeVideoReadCloser struct {
	io.ReadCloser
	release func()
}

func (body *nativeVideoReadCloser) Close() error {
	defer body.release()
	return body.ReadCloser.Close()
}

type nativeVideoReader struct {
	state       *nativeVideoRequestState
	offset, end int64
	current     io.ReadCloser
}

func (body *nativeVideoReader) Close() error {
	if body.current != nil {
		return body.current.Close()
	}
	return nil
}

func (body *nativeVideoReader) openGap(end int64) error {
	state := body.state
	request := state.request.Clone(state.request.Context())
	request.Header.Set("Range", fmt.Sprintf("bytes=%d-%d", body.offset, end-1))
	request.Header.Set("If-Range", state.version.etag)
	started := state.session.sequence.Add(1)
	response, err := state.stream.nativeRequest(request)
	if err != nil {
		return err
	}
	version, start := nativeVideoResponse(response, false)
	if response.StatusCode != http.StatusPartialContent || start != body.offset || response.ContentLength != end-body.offset {
		if response.StatusCode != http.StatusOK {
			version = nativeVideoVersion{}
		}
	}
	if version.id != state.version.id || response.StatusCode != http.StatusPartialContent {
		state.session.observe(state.asset, started, version)
		_ = response.Body.Close()
		return errSharedMediaChanged
	}
	body.current = state.record(response, start, started)
	return nil
}

func (body *nativeVideoReader) Read(buffer []byte) (int, error) {
	state := body.state
	for body.offset < body.end {
		if err := state.request.Context().Err(); err != nil {
			return 0, err
		}
		if body.current == nil {
			data, next := state.stream.videoDisk.read(state.asset, state.version.id, body.offset, body.end)
			if len(data) != 0 {
				body.current = io.NopCloser(bytes.NewReader(data))
			} else if err := body.openGap(next); err != nil {
				return 0, err
			}
		}
		n, err := body.current.Read(buffer)
		body.offset += int64(n)
		if err == io.EOF {
			_ = body.current.Close()
			body.current = nil
			if n == 0 {
				continue
			}
			err = nil
		}
		return n, err
	}
	return 0, io.EOF
}

type nativeVideoRecorder struct {
	io.ReadCloser
	state       *nativeVideoRequestState
	buffer      []byte
	offset, end int64
	started     uint64
	skip        bool
}

func (state *nativeVideoRequestState) record(response *http.Response, start int64, started uint64) *nativeVideoRecorder {
	return &nativeVideoRecorder{
		ReadCloser: response.Body, state: state, offset: start, end: start + response.ContentLength, started: started,
	}
}

func (body *nativeVideoRecorder) Read(buffer []byte) (int, error) {
	n, err := body.ReadCloser.Read(buffer)
	if body.skip {
		return n, err
	}
	for data := buffer[:n]; len(data) > 0; {
		size := min(nativeSharedBlockSize, body.end-body.offset)
		if size <= 0 {
			body.skip = true
			return n, io.ErrUnexpectedEOF
		}
		if cap(body.buffer) == 0 {
			body.buffer = make([]byte, 0, size)
		}
		take := min(int(size)-len(body.buffer), len(data))
		body.buffer = append(body.buffer, data[:take]...)
		data = data[take:]
		if int64(len(body.buffer)) == size {
			state := body.state
			if body.offset == 0 && strings.HasPrefix(nativeHLSText(body.buffer[:min(len(body.buffer), 512)]), "#EXTM3U") {
				body.skip = true
				state.session.observe(state.asset, body.started, nativeVideoVersion{})
				state.release()
				break
			}
			state.stream.videoDisk.write(state.generation, state.asset, state.version.id, body.offset, body.buffer)
			body.offset += size
			body.buffer = body.buffer[:0]
			if body.offset == body.end && state.version.etag == "" && (err == nil || err == io.EOF) {
				state.session.observe(state.asset, body.started, state.version)
			}
			if body.offset == body.end || body.end > hlsSegmentLimit && !state.segment {
				state.release()
			}
		}
	}
	if err == io.EOF && !body.skip && body.offset < body.end {
		err = io.ErrUnexpectedEOF
	}
	return n, err
}

func (body *nativeVideoRecorder) Close() error {
	err := body.ReadCloser.Close()
	state := body.state
	if !body.skip && state.version.etag != "" && state.version.ranges && len(body.buffer) >= 4<<10 &&
		(body.offset != 0 || !strings.HasPrefix(nativeHLSText(body.buffer[:512]), "#EXTM3U")) {
		state.stream.videoDisk.write(state.generation, state.asset, state.version.id, body.offset, body.buffer)
	}
	body.buffer = nil
	return err
}
