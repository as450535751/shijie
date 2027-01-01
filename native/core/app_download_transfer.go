package core

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"path"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

var (
	errNativeDownloadMediaChanged = errors.New("下载地址或媒体内容已变化，原有下载已保留")
	errNativeDownloadIncomplete   = fmt.Errorf("媒体文件未接收完整，点击继续下载：%w", io.ErrUnexpectedEOF)
)

var downloadTransformSlots = make(chan struct{}, 2)

const nativeDownloadSniffSize = 512

func nativeDownloadDirectMediaPath(raw string) bool {
	switch strings.ToLower(path.Ext(raw)) {
	case ".mp4", ".m4v", ".mov", ".mkv", ".webm", ".avi", ".flv", ".wmv",
		".ts", ".m2ts", ".mpg", ".mpeg", ".3gp", ".m4s":
		return true
	}
	return false
}

func (manager *nativeDownloads) sniffDownloadPlaylist(ctx context.Context, media ProviderMedia) (ProviderMedia, bool) {
	if manager.engine == nil || manager.engine.downloader == nil || manager.engine.downloader.client == nil {
		return media, false
	}
	requestCtx, cancel := context.WithCancel(ctx)
	defer cancel()
	request, err := http.NewRequestWithContext(requestCtx, http.MethodGet, media.URL, nil)
	if err != nil {
		return media, false
	}
	request.Header.Set("User-Agent", UserAgent)
	request.Header.Set("Referer", media.Referer)
	request.Header.Set("Accept-Encoding", "identity")
	request.Header.Set("Range", fmt.Sprintf("bytes=0-%d", nativeDownloadSniffSize-1))
	client := *manager.engine.downloader.client
	client.Timeout = 0
	timeout := time.AfterFunc(30*time.Second, cancel)
	response, err := manager.engine.downloader.doMediaRequestWithClient(request, &client)
	timeout.Stop()
	if err != nil {
		return media, false
	}
	defer response.Body.Close()
	if response.StatusCode != http.StatusOK && response.StatusCode != http.StatusPartialContent {
		return media, false
	}
	if encoding := response.Header.Get("Content-Encoding"); encoding != "" && !strings.EqualFold(encoding, "identity") {
		return media, false
	}
	contentType := strings.ToLower(response.Header.Get("Content-Type"))
	body, _ := io.ReadAll(io.LimitReader(response.Body, nativeDownloadSniffSize))
	if !strings.Contains(contentType, "mpegurl") && !strings.HasPrefix(nativeHLSText(body), "#EXTM3U") {
		return media, false
	}
	return media, true
}

type nativeDownloadFileState struct {
	URL       string `json:"url"`
	Validator string `json:"validator"`
	Total     int64  `json:"total"`
	Complete  bool   `json:"complete"`
	Received  int64  `json:"received,omitempty"`
	Chunk     int    `json:"chunk,omitempty"`
}

const (
	nativeDownloadProgressFile = "download-progress.json"
	nativeDownloadChunkSize    = int64(8 << 20)
)

type nativeDownloadAssetProgress struct {
	URL       string `json:"url,omitempty"`
	Decoded   bool   `json:"decoded,omitempty"`
	Received  int64  `json:"received"`
	Total     int64  `json:"total,omitempty"`
	Complete  bool   `json:"complete,omitempty"`
	Chunk     int    `json:"chunk,omitempty"`
	Validator string `json:"validator,omitempty"`
}

type nativeDownloadProgress struct {
	Entry       string                                  `json:"entry"`
	Fingerprint string                                  `json:"fingerprint"`
	Quality     int                                     `json:"quality"`
	ChunkSize   int64                                   `json:"chunkSize,omitempty"`
	Chunked     bool                                    `json:"chunked,omitempty"`
	Assets      map[string]*nativeDownloadAssetProgress `json:"assets"`
}

func (manager *nativeDownloads) transferMedia(ctx context.Context, job nativeDownloadJob, media ProviderMedia) (nativeDownloadResult, error) {
	ctx = providerMediaContext(ctx, media.Credentials)
	bundle := nativeDownloadBundle{quality: media.Quality, playlists: map[string][]byte{}, originals: map[string][]byte{}}
	parsed, err := url.Parse(media.URL)
	if err != nil || !IsProviderHTTPMediaURL(media.URL) {
		return nativeDownloadResult{}, errors.New("下载地址无效")
	}
	hls := media.MediaTransform != (MediaTransform{}) || media.Playlist != "" || strings.HasSuffix(strings.ToLower(parsed.Path), ".m3u8")
	if !hls && !nativeDownloadDirectMediaPath(parsed.Path) {
		media, hls = manager.sniffDownloadPlaylist(ctx, media)
	}
	entry := "media.mp4"
	if hls {
		bundle, err = manager.downloadBundle(ctx, media, job.Quality)
		if err != nil {
			return nativeDownloadResult{}, err
		}
		entry = "index.m3u8"
	} else {
		bundle.assets = []nativeDownloadAsset{{address: media.URL, name: entry}}
	}
	directory := manager.jobDirectory(job)
	unlock := lockDownloadDirectory(directory)
	defer unlock()
	mediaURLKey := media.URL
	if hls {
		mediaURLKey = nativeDownloadURLKey(media.URL)
	}
	identity := entry + "\x00" + mediaURLKey + "\x00" + hex.EncodeToString(media.CENCKey) + "\x00" + strconv.Itoa(bundle.quality)
	if hls {
		for _, asset := range bundle.assets {
			identity += "\x00" + nativeDownloadURLKey(asset.address) + "\x00" + string(asset.data)
		}
		encoded, _ := json.Marshal(bundle.playlists)
		identity += "\x00" + string(encoded)
	}
	fingerprint := sha256.Sum256([]byte(identity))
	fingerprintHex := hex.EncodeToString(fingerprint[:])
	sourceIdentity := entry + "\x00" + mediaURLKey + "\x00" +
		hex.EncodeToString(media.CENCKey) + "\x00" +
		hex.EncodeToString(media.HLSKey) + "\x00" +
		strconv.Itoa(bundle.quality)
	sourceHash := sha256.Sum256([]byte(sourceIdentity))
	sourceHex := hex.EncodeToString(sourceHash[:])
	marker := filepath.Join(directory, ".bundle")
	sourceMarker := filepath.Join(directory, ".source")
	previous, _ := os.ReadFile(marker)
	if len(previous) > 0 && string(previous) != fingerprintHex {
		files, err := os.ReadDir(directory)
		if err != nil {
			return nativeDownloadResult{}, err
		}
		for _, file := range files {
			if file.Name() == ".bundle" || strings.HasSuffix(file.Name(), ".json") {
				continue
			}
			info, err := file.Info()
			if err != nil {
				return nativeDownloadResult{}, err
			}
			if info.Size() > 0 {
				knownSource, _ := os.ReadFile(sourceMarker)
				if len(knownSource) == 0 || string(knownSource) != sourceHex {
					if nativeDownloadPlaylistText(filepath.Join(directory, "media.mp4")) {
						if err := os.RemoveAll(directory); err != nil {
							return nativeDownloadResult{}, errors.New("无法替换旧的下载文件")
						}
						break
					}
					return nativeDownloadResult{}, errNativeDownloadMediaChanged
				}
				if err := os.RemoveAll(directory); err != nil {
					return nativeDownloadResult{}, errors.New("无法替换旧的下载文件")
				}
				break
			}
		}
	}
	if err := os.MkdirAll(directory, 0700); err != nil {
		return nativeDownloadResult{}, errors.New("无法创建下载文件，请检查存储空间")
	}
	if err := nativeDownloadWrite(marker, []byte(fingerprintHex)); err != nil {
		return nativeDownloadResult{}, err
	}
	if err := nativeDownloadWrite(sourceMarker, []byte(sourceHex)); err != nil {
		return nativeDownloadResult{}, err
	}
	progress := manager.loadProgress(directory, entry, fingerprintHex, bundle.quality)
	if progress.Entry != entry || progress.Fingerprint != fingerprintHex {
		progress = nativeDownloadProgress{Entry: entry, Fingerprint: fingerprintHex, Quality: bundle.quality, Assets: map[string]*nativeDownloadAssetProgress{}}
	}
	if !hls {
		ctx, release := manager.openNativePlaybackDownload(ctx, job, media)
		defer release()
		asset := bundle.assets[0]
		size, err := manager.downloadFileChunked(ctx, asset.address, media.Referer, filepath.Join(directory, asset.name), progress, job.cacheIdentity != "", func(received, total int64) {
			fraction := 0.0
			if total > 0 {
				fraction = float64(received) / float64(total)
			}
			manager.progress(job.ID, received, total, fraction)
		})
		if err != nil {
			return nativeDownloadResult{}, err
		}
		manager.progress(job.ID, size, size, 1)
		_ = manager.saveProgress(directory, progress)
		result := nativeDownloadResult{file: entry, key: hex.EncodeToString(media.CENCKey), quality: bundle.quality}
		if job.cacheIdentity != "" && nativeSharedMP4Exclusion(media) == "" {
			result.media = nativeInspectCompletedMedia(filepath.Join(directory, entry), nativePlaybackMediaIdentity(media), progress.Assets[entry])
		}
		return result, nil
	}
	var completedBytes int64
	var completedChunks int64
	var stateMu sync.Mutex
	var firstErr error
	var failed atomic.Bool
	inflight := map[string]int64{}
	var reportedBytes, reportedTotal int64
	report := func() {
		stateMu.Lock()
		downloaded := completedBytes
		for _, received := range inflight {
			downloaded += received
		}
		estimate := estimateChunkedTotal(completedBytes, completedChunks, len(bundle.assets))
		overall := estimate
		fraction := 0.0
		if len(bundle.assets) > 0 {
			fraction = float64(completedChunks) / float64(len(bundle.assets))
		}
		if overall > 0 {
			if overall < downloaded {
				overall = downloaded
			}
			fraction = float64(downloaded) / float64(overall)
		}
		if downloaded > reportedBytes {
			reportedBytes = downloaded
		}
		if overall > reportedTotal {
			reportedTotal = overall
		}
		progressBytes, progressTotal := reportedBytes, reportedTotal
		stateMu.Unlock()
		manager.progress(job.ID, progressBytes, progressTotal, fraction)
	}
	downloadCtx, cancelDownloads := context.WithCancel(ctx)
	defer cancelDownloads()
	const parallel = 8
	slots := make(chan struct{}, parallel)
	var pending sync.WaitGroup
	for index, asset := range bundle.assets {
		if ctx.Err() != nil || failed.Load() {
			break
		}
		target := filepath.Join(directory, asset.name)
		if asset.data != nil {
			stateMu.Lock()
			state := progress.Assets[asset.name]
			if state == nil {
				state = &nativeDownloadAssetProgress{URL: asset.address}
				progress.Assets[asset.name] = state
			}
			err := nativeDownloadWrite(target, asset.data)
			size := int64(len(asset.data))
			if err == nil {
				state.Received, state.Total, state.Complete = size, size, true
				completedBytes += size
				completedChunks++
			}
			stateMu.Unlock()
			if err != nil {
				stateMu.Lock()
				if firstErr == nil {
					firstErr = err
				}
				stateMu.Unlock()
				failed.Store(true)
				break
			}
			report()
			continue
		}
		pending.Add(1)
		go func(index int, asset nativeDownloadAsset, target string) {
			defer pending.Done()
			select {
			case slots <- struct{}{}:
			case <-downloadCtx.Done():
				return
			}
			defer func() { <-slots }()
			stateMu.Lock()
			state := progress.Assets[asset.name]
			if state == nil {
				state = &nativeDownloadAssetProgress{URL: asset.address}
				progress.Assets[asset.name] = state
			}
			state.URL = asset.address
			state.Decoded = asset.transform != ""
			cached := state.Complete && state.Received > 0
			if cached {
				if info, statErr := os.Stat(target); statErr != nil || info.Size() != state.Received || info.Size() <= 0 {
					state.Received, state.Complete = 0, false
					cached = false
				}
			}
			stateMu.Unlock()
			if cached {
				stateMu.Lock()
				completedBytes += state.Received
				completedChunks++
				stateMu.Unlock()
				report()
				return
			}
			var size int64
			var err error
			if asset.transform != "" {
				size, err = manager.downloadTransformedSegment(downloadCtx, asset, media.Referer, target)
			} else {
				size, err = manager.downloadFile(downloadCtx, asset.address, media.Referer, target, asset.key, func(received, total int64) {
					stateMu.Lock()
					inflight[asset.name] = received
					stateMu.Unlock()
					report()
				})
			}
			stateMu.Lock()
			delete(inflight, asset.name)
			if err != nil {
				if firstErr == nil {
					firstErr = err
				}
				stateMu.Unlock()
				failed.Store(true)
				return
			}
			state.Received, state.Total, state.Complete = size, size, true
			completedBytes += size
			completedChunks++
			saveErr := manager.saveProgress(directory, progress)
			stateMu.Unlock()
			if saveErr != nil {
				stateMu.Lock()
				if firstErr == nil {
					firstErr = saveErr
				}
				stateMu.Unlock()
				failed.Store(true)
				return
			}
			manager.publishHLSAsset(job.ID, media, bundle, fingerprintHex, asset, size)
			report()
		}(index, asset, target)
	}
	pending.Wait()
	if err := ctx.Err(); err != nil {
		return nativeDownloadResult{}, err
	}
	if firstErr != nil {
		return nativeDownloadResult{}, firstErr
	}
	for name, body := range bundle.playlists {
		if err := nativeDownloadWrite(filepath.Join(directory, name), body); err != nil {
			return nativeDownloadResult{}, err
		}
	}
	for name, body := range bundle.originals {
		if err := nativeDownloadWrite(filepath.Join(directory, name+".orig"), body); err != nil {
			return nativeDownloadResult{}, err
		}
	}
	manager.progress(job.ID, completedBytes, completedBytes, 1)
	result := nativeDownloadResult{file: entry, key: hex.EncodeToString(media.CENCKey), quality: bundle.quality}
	if hls {
		result.hls = manager.nativeHLSPlaybackRecord(media, bundle, fingerprintHex, directory)
	}
	return result, nil
}

type downloadSegmentReader struct {
	io.ReadCloser
	ctx        context.Context
	inactivity *time.Timer
	rate       *downloadRateLimiter
}

func (r *downloadSegmentReader) Read(p []byte) (int, error) {
	n, err := r.ReadCloser.Read(p[:min(len(p), 64<<10)])
	if n > 0 {
		r.inactivity.Reset(30 * time.Second)
		if waitErr := r.rate.wait(r.ctx, n); waitErr != nil {
			return n, waitErr
		}
	}
	return n, err
}

func (manager *nativeDownloads) downloadTransformedSegment(ctx context.Context, asset nativeDownloadAsset, referer, target string) (int64, error) {
	select {
	case downloadTransformSlots <- struct{}{}:
		defer func() { <-downloadTransformSlots }()
	case <-ctx.Done():
		return 0, ctx.Err()
	}
	requestCtx, cancel := context.WithCancel(ctx)
	defer cancel()
	inactivity := time.AfterFunc(30*time.Second, cancel)
	defer inactivity.Stop()
	request, err := http.NewRequestWithContext(requestCtx, http.MethodGet, asset.address, nil)
	if err != nil {
		return 0, err
	}
	request.Header.Set("User-Agent", UserAgent)
	request.Header.Set("Referer", referer)
	request.Header.Set("Accept-Encoding", "identity")
	client := *manager.engine.downloader.client
	client.Timeout = 0
	response, err := manager.engine.downloader.doMediaRequestWithClient(request, &client)
	if err != nil {
		if ctx.Err() != nil {
			return 0, ctx.Err()
		}
		if requestCtx.Err() != nil {
			return 0, errors.New("下载连接 30 秒没有响应，请检查网络后继续")
		}
		var transport *url.Error
		if errors.As(err, &transport) {
			return 0, fmt.Errorf("下载连接失败：%w", transport.Err)
		}
		return 0, err
	}
	defer response.Body.Close()
	if response.StatusCode != http.StatusOK && response.StatusCode != http.StatusPartialContent {
		return 0, nativeDownloadError(response.StatusCode)
	}
	if encoding := response.Header.Get("Content-Encoding"); encoding != "" && !strings.EqualFold(encoding, "identity") {
		return 0, errors.New("服务器返回了压缩媒体响应，无法安全下载")
	}
	if contentType := strings.ToLower(response.Header.Get("Content-Type")); strings.Contains(contentType, "text/html") ||
		strings.Contains(contentType, "application/json") {
		return 0, fmt.Errorf("下载地址返回的类型是 %s，不是视频，请刷新下载地址后重试", Truncate(contentType, 64))
	}
	response.Body = &downloadSegmentReader{response.Body, requestCtx, inactivity, &manager.rate}
	data, err := readTransformedHLS(requestCtx, response, asset.transform, false, hlsSegmentLimit)
	if ctx.Err() != nil {
		return 0, ctx.Err()
	}
	if requestCtx.Err() != nil {
		return 0, errors.New("下载连接 30 秒没有响应，请检查网络后继续")
	}
	if err != nil {
		return 0, err
	}
	if err := nativeDownloadWrite(target, data); err != nil {
		return 0, err
	}
	return int64(len(data)), nil
}

func estimateChunkedTotal(completedBytes, completedChunks int64, totalChunks int) int64 {
	if completedChunks <= 0 || totalChunks <= 0 || completedBytes <= 0 {
		return 0
	}
	if completedChunks < 8 && completedChunks*20 < int64(totalChunks) {
		return 0
	}
	estimate := completedBytes / completedChunks * int64(totalChunks)
	if completedChunks*2 < int64(totalChunks) && estimate > completedBytes*20 {
		estimate = completedBytes * 20
	}
	return estimate
}

var nativeDownloadTransferLocks sync.Map

func lockDownloadDirectory(directory string) func() {
	value, _ := nativeDownloadTransferLocks.LoadOrStore(directory, &sync.Mutex{})
	mutex := value.(*sync.Mutex)
	mutex.Lock()
	return mutex.Unlock
}

func (manager *nativeDownloads) publishHLSAsset(id string, media ProviderMedia, bundle nativeDownloadBundle, fingerprint string, asset nativeDownloadAsset, size int64) {
	if size <= 0 || asset.data != nil && len(asset.data) > 0 {
		return
	}
	manager.mu.Lock()
	record := manager.jobs[id]
	if record == nil {
		manager.mu.Unlock()
		return
	}
	if manager.hlsPlayback == nil {
		manager.hlsPlayback = map[string]*nativeHLSPlaybackRecord{}
	}
	playback := manager.hlsPlayback[id]
	if playback == nil {
		playback = &nativeHLSPlaybackRecord{
			Identity: nativeHLSProof(media).identity(), Quality: bundle.quality,
			URL: media.URL, Fingerprint: fingerprint,
		}
		manager.hlsPlayback[id] = playback
	}
	found := false
	for _, current := range playback.Assets {
		if current.File == asset.name {
			found = true
			break
		}
	}
	if !found {
		playback.Assets = append(playback.Assets, nativeHLSPlaybackAsset{
			File: asset.name, Address: asset.address, Kind: nativeHLSAssetKind(asset.name, nil, asset.transform != ""),
			Size: size, Original: bundle.original[asset.name],
		})
	}
	record.HLSPlayback = playback
	manager.mu.Unlock()
}

func (manager *nativeDownloads) nativeHLSPlaybackRecord(media ProviderMedia, bundle nativeDownloadBundle, fingerprint, directory string) *nativeHLSPlaybackRecord {
	record := &nativeHLSPlaybackRecord{Identity: nativeHLSProof(media).identity(), Quality: bundle.quality, URL: media.URL, Fingerprint: fingerprint}
	record.Assets = make([]nativeHLSPlaybackAsset, 0, len(bundle.assets))
	for _, asset := range bundle.assets {
		kind := nativeHLSAssetKind(asset.name, asset.data, asset.transform != "")
		size := int64(len(asset.data))
		if asset.data == nil {
			if info, err := os.Stat(filepath.Join(directory, asset.name)); err == nil && info.Mode().IsRegular() {
				size = info.Size()
			}
		}
		if size <= 0 {
			continue
		}
		record.Assets = append(record.Assets, nativeHLSPlaybackAsset{
			File: asset.name, Address: asset.address, Kind: kind, Size: size,
			Original: bundle.original[asset.name],
		})
	}
	return record
}

func (manager *nativeDownloads) hlsPlaybackFromProgress(record nativeDownloadRecord) *nativeHLSPlaybackRecord {
	if record.cachedMedia == nil || !nativePlaybackMediaHLS(*record.cachedMedia) {
		return nil
	}
	directory := manager.jobDirectory(record.nativeDownloadJob)
	marker, err := os.ReadFile(filepath.Join(directory, ".bundle"))
	if err != nil {
		return nil
	}
	progress := manager.loadProgress(directory, "index.m3u8", string(marker), record.Quality)
	if progress.Fingerprint != string(marker) {
		return nil
	}
	record.HLSPlayback = &nativeHLSPlaybackRecord{Identity: nativeHLSProof(*record.cachedMedia).identity(), Quality: progress.Quality,
		URL: record.cachedMedia.URL, Fingerprint: string(marker)}
	for name, asset := range progress.Assets {
		if asset == nil || !asset.Complete || asset.Received <= 0 || filepath.Base(name) != name || strings.ContainsAny(name, "/\\:") {
			continue
		}
		info, statErr := os.Stat(filepath.Join(directory, name))
		if statErr != nil || !info.Mode().IsRegular() || info.Size() != asset.Received {
			continue
		}
		record.HLSPlayback.Assets = append(record.HLSPlayback.Assets, nativeHLSPlaybackAsset{
			File: name, Address: asset.URL, Kind: nativeHLSAssetKind(name, nil, asset.Decoded), Size: asset.Received,
		})
	}
	if len(record.HLSPlayback.Assets) == 0 {
		return nil
	}
	return record.HLSPlayback
}

func (manager *nativeDownloads) progressPath(directory string) string {
	return filepath.Join(directory, nativeDownloadProgressFile)
}

func (manager *nativeDownloads) loadProgress(directory, entry, fingerprint string, quality int) nativeDownloadProgress {
	progress := nativeDownloadProgress{Entry: entry, Fingerprint: fingerprint, Quality: quality, Assets: map[string]*nativeDownloadAssetProgress{}}
	data, err := os.ReadFile(manager.progressPath(directory))
	if err != nil || len(data) > 4<<20 {
		return progress
	}
	if json.Unmarshal(data, &progress) != nil || progress.Entry != entry || progress.Fingerprint != fingerprint || progress.Quality != quality || progress.Assets == nil {
		return nativeDownloadProgress{Entry: entry, Fingerprint: fingerprint, Quality: quality, Assets: map[string]*nativeDownloadAssetProgress{}}
	}
	for name, asset := range progress.Assets {
		if asset == nil || filepath.Base(name) != name || strings.ContainsAny(name, `/\:`) {
			delete(progress.Assets, name)
			continue
		}
		asset.Received = max(0, asset.Received)
		asset.Total = max(0, asset.Total)
	}
	return progress
}

func (manager *nativeDownloads) saveProgress(directory string, progress nativeDownloadProgress) error {
	data, err := json.Marshal(progress)
	if err != nil {
		return err
	}
	if len(data) > 4<<20 {
		return errors.New("下载进度记录超过保存上限，请检查下载文件")
	}
	if err := nativeDownloadWrite(manager.progressPath(directory), data); err != nil {
		return errors.New("保存下载进度失败，请检查剩余存储空间")
	}
	return nil
}

func nativeDownloadChunkCount(total, chunkSize int64) int {
	if total <= 0 || chunkSize <= 0 {
		return 1
	}
	count := int((total + chunkSize - 1) / chunkSize)
	if count > 5000 {
		count = 5000
	}
	return max(1, count)
}

func (manager *nativeDownloads) downloadFileChunked(ctx context.Context, address, referer, target string, progress nativeDownloadProgress, requireStrongValidator bool, onProgress func(int64, int64)) (int64, error) {
	name := filepath.Base(target)
	asset := progress.Assets[name]
	if asset == nil || nativeDownloadURLKey(asset.URL) != nativeDownloadURLKey(address) {
		asset = &nativeDownloadAssetProgress{URL: address}
		progress.Assets[name] = asset
	}
	if asset.Complete && asset.Received > 0 {
		if info, err := os.Stat(target); err == nil && info.Mode().IsRegular() && info.Size() == asset.Received {
			onProgress(asset.Received, asset.Received)
			return asset.Received, nil
		}
	}
	requestCtx, cancel := context.WithCancel(ctx)
	defer cancel()
	request, err := http.NewRequestWithContext(requestCtx, http.MethodGet, address, nil)
	if err != nil {
		return 0, err
	}
	request.Header.Set("User-Agent", UserAgent)
	request.Header.Set("Referer", referer)
	request.Header.Set("Accept-Encoding", "identity")
	request.Header.Set("Range", "bytes=0-0")
	client := *manager.engine.downloader.client
	client.Timeout = 0
	probeTimeout := time.AfterFunc(30*time.Second, cancel)
	response, err := manager.nativePlaybackDownloadRequest(request, &client)
	probeTimeout.Stop()
	if err != nil {
		return 0, manager.chunkDownloadError(ctx, err)
	}
	response.Body.Close()
	if response.StatusCode != http.StatusOK && response.StatusCode != http.StatusPartialContent {
		return 0, nativeDownloadError(response.StatusCode)
	}
	if encoding := response.Header.Get("Content-Encoding"); encoding != "" && encoding != "identity" {
		return 0, errors.New("服务器返回了压缩媒体响应，无法安全续传")
	}
	contentType := strings.ToLower(response.Header.Get("Content-Type"))
	if strings.Contains(contentType, "text/html") || strings.Contains(contentType, "application/json") {
		return 0, fmt.Errorf("下载地址返回的类型是 %s，不是视频，请刷新下载地址后重试", Truncate(contentType, 64))
	}
	rangeSupported := response.StatusCode == http.StatusPartialContent
	total := response.ContentLength
	if total < 0 {
		total = 0
	}
	validator := nativeDownloadValidator(response.Header)
	if rangeSupported {
		start, end, full, valid := nativeDownloadRange(response.Header.Get("Content-Range"))
		if !valid || start != 0 || end != 0 || (response.ContentLength >= 0 && response.ContentLength != 1) {
			return 0, errors.New("服务器返回的分块范围不正确，已停止下载")
		}
		if requireStrongValidator && !nativeStrongETag(validator) {
			return 0, errNativeDownloadMediaChanged
		}
		total = full
	} else if requireStrongValidator {
		return 0, errNativeDownloadMediaChanged
	}
	if total <= 0 {
		total = 0
	}
	chunkSize := nativeDownloadChunkSize
	if total > 0 && total <= chunkSize {
		chunkSize = total
	}
	if asset.Total != total || asset.Validator != validator {
		asset.Received, asset.Complete, asset.Chunk = 0, false, -1
	}
	asset.Total, asset.Validator, asset.URL = total, validator, address
	progress.Chunked = true
	progress.ChunkSize = chunkSize
	count := nativeDownloadChunkCount(total, chunkSize)
	if !rangeSupported {
		count = 1
	}
	completedBytes := int64(0)
	for index := 0; index < count; index++ {
		if err := ctx.Err(); err != nil {
			return completedBytes, err
		}
		hasRange := rangeSupported && total > 0
		start := int64(index) * chunkSize
		end := start
		expected := int64(0)
		if hasRange {
			end = min(total, start+chunkSize) - 1
			expected = end - start + 1
		}
		part := fmt.Sprintf("%s.part%d", target, index)
		metadata := nativeDownloadFileState{URL: address, Validator: validator, Total: total, Chunk: index}
		var old nativeDownloadFileState
		data, readErr := os.ReadFile(part + ".json")
		validMetadata := readErr == nil && json.Unmarshal(data, &old) == nil &&
			nativeDownloadURLKey(old.URL) == nativeDownloadURLKey(address) && old.Chunk == index
		var offset int64
		if info, statErr := os.Stat(part); validMetadata && statErr == nil && info.Size() > 0 {
			if old.Validator != validator || old.Total != total {
				return completedBytes, errNativeDownloadMediaChanged
			}
			if hasRange && info.Size() == expected && old.Complete && old.Received == expected {
				completedBytes += expected
				onProgress(completedBytes, total)
				continue
			}
			if hasRange && info.Size() < expected {
				offset = info.Size()
			}
		}
		size, err := manager.downloadChunk(requestCtx, address, referer, part, start, end, total, offset, hasRange, requireStrongValidator, metadata, func(received int64) {
			onProgress(completedBytes+received, total)
		})
		if err != nil {
			return completedBytes, err
		}
		completedBytes += size
		metadata.Received, metadata.Complete = size, true
		encoded, _ := json.Marshal(metadata)
		if err := nativeDownloadWrite(part+".json", encoded); err != nil {
			return completedBytes, err
		}
		asset.Received, asset.Complete, asset.Chunk = completedBytes, index == count-1, index
		if err := manager.saveProgress(filepath.Dir(target), progress); err != nil {
			return completedBytes, err
		}
	}
	if err := manager.joinDownloadChunks(target, count); err != nil {
		return completedBytes, err
	}
	asset.Received, asset.Complete, asset.Chunk = completedBytes, true, count-1
	_ = os.Remove(target + ".json")
	return completedBytes, nil
}

func (manager *nativeDownloads) chunkDownloadError(ctx context.Context, err error) error {
	if ctx.Err() != nil {
		return ctx.Err()
	}
	var transport *url.Error
	if errors.As(err, &transport) {
		return fmt.Errorf("下载连接失败：%w", transport.Err)
	}
	return err
}

func (manager *nativeDownloads) downloadChunk(ctx context.Context, address, referer, part string, start, end, total, offset int64, hasRange, requireStrongValidator bool, metadata nativeDownloadFileState, onProgress func(int64)) (int64, error) {
	expected := total
	if hasRange {
		expected = end - start + 1
	}
	requestCtx, cancel := context.WithCancel(ctx)
	defer cancel()
	request, err := http.NewRequestWithContext(requestCtx, http.MethodGet, address, nil)
	if err != nil {
		return offset, err
	}
	request.Header.Set("User-Agent", UserAgent)
	request.Header.Set("Referer", referer)
	request.Header.Set("Accept-Encoding", "identity")
	if hasRange {
		request.Header.Set("Range", fmt.Sprintf("bytes=%d-%d", start+offset, end))
		if metadata.Validator != "" {
			request.Header.Set("If-Range", metadata.Validator)
		}
	}
	inactivity := time.AfterFunc(60*time.Second, cancel)
	defer inactivity.Stop()
	client := *manager.engine.downloader.client
	client.Timeout = 0
	response, err := manager.nativePlaybackDownloadRequest(request, &client)
	if err != nil {
		if ctx.Err() == nil && requestCtx.Err() != nil {
			return offset, errNativeDownloadIncomplete
		}
		return offset, manager.chunkDownloadError(ctx, err)
	}
	defer response.Body.Close()
	if hasRange && (response.StatusCode == http.StatusRequestedRangeNotSatisfiable || response.StatusCode == http.StatusOK) {
		return offset, errNativeDownloadMediaChanged
	}
	if response.StatusCode != http.StatusPartialContent && response.StatusCode != http.StatusOK {
		return offset, nativeDownloadError(response.StatusCode)
	}
	if encoding := response.Header.Get("Content-Encoding"); encoding != "" && encoding != "identity" {
		return offset, errors.New("服务器返回了压缩媒体响应，无法安全续传")
	}
	if contentType := strings.ToLower(response.Header.Get("Content-Type")); strings.Contains(contentType, "text/html") || strings.Contains(contentType, "application/json") {
		return offset, errors.New("下载地址未返回视频数据，请刷新下载地址后重试")
	}
	validator := nativeDownloadValidator(response.Header)
	if validator != "" && metadata.Validator != "" && validator != metadata.Validator {
		return offset, errNativeDownloadMediaChanged
	}
	if hasRange {
		rangeStart, rangeEnd, full, valid := nativeDownloadRange(response.Header.Get("Content-Range"))
		if !valid || rangeStart != start+offset || rangeEnd != end || full != total ||
			(response.ContentLength >= 0 && response.ContentLength != expected-offset) {
			return offset, errors.New("服务器返回的分块范围不正确，已停止下载")
		}
		if requireStrongValidator && !nativeStrongETag(validator) {
			return offset, errNativeDownloadMediaChanged
		}
	} else if response.StatusCode != http.StatusOK || (expected > 0 && response.ContentLength >= 0 && expected != response.ContentLength) {
		return offset, errNativeDownloadMediaChanged
	}
	flags := os.O_CREATE | os.O_WRONLY
	if offset == 0 {
		flags |= os.O_TRUNC
	} else {
		flags |= os.O_APPEND
	}
	file, err := os.OpenFile(part, flags, 0600)
	if err != nil {
		return offset, errors.New("无法写入下载文件，请检查存储空间")
	}
	encoded, _ := json.Marshal(metadata)
	if err := nativeDownloadWrite(part+".json", encoded); err != nil {
		_ = file.Close()
		return offset, err
	}
	received := offset
	buffer := make([]byte, 64<<10)
	for {
		n, readErr := response.Body.Read(buffer)
		if n > 0 {
			if expected > 0 && received+int64(n) > expected {
				err = errors.New("媒体响应超过声明的分块大小")
				break
			}
			written, writeErr := file.Write(buffer[:n])
			received += int64(written)
			if writeErr != nil || written != n {
				err = errors.New("写入下载文件失败，请检查剩余空间")
				break
			}
			inactivity.Reset(30 * time.Second)
			onProgress(received)
			if waitErr := manager.rate.wait(ctx, written); waitErr != nil {
				err = waitErr
				break
			}
		}
		if readErr != nil {
			if readErr != io.EOF {
				err = errNativeDownloadIncomplete
			}
			break
		}
	}
	if err == nil {
		err = ctx.Err()
	}
	if err == nil && (received == 0 || expected > 0 && received != expected) {
		err = errNativeDownloadIncomplete
	}
	if err == nil {
		err = file.Sync()
	}
	closeErr := file.Close()
	if err != nil {
		return received, err
	}
	return received, closeErr
}

func (manager *nativeDownloads) joinDownloadChunks(target string, count int) error {
	temporary := target + ".join"
	file, err := os.OpenFile(temporary, os.O_CREATE|os.O_TRUNC|os.O_WRONLY, 0600)
	if err != nil {
		return errors.New("无法写入下载文件，请检查存储空间")
	}
	buffer := make([]byte, 256<<10)
	for index := 0; index < count; index++ {
		part := fmt.Sprintf("%s.part%d", target, index)
		input, openErr := os.Open(part)
		if openErr != nil {
			file.Close()
			_ = os.Remove(temporary)
			return errors.New("下载分块缺失，点击重试可继续")
		}
		_, copyErr := io.CopyBuffer(file, input, buffer)
		closeErr := input.Close()
		if copyErr != nil {
			file.Close()
			_ = os.Remove(temporary)
			return errors.New("合并下载分块失败，点击重试可继续")
		}
		if closeErr != nil {
			file.Close()
			_ = os.Remove(temporary)
			return closeErr
		}
	}
	if err := file.Sync(); err != nil {
		file.Close()
		_ = os.Remove(temporary)
		return err
	}
	if err := file.Close(); err != nil {
		_ = os.Remove(temporary)
		return err
	}
	if err := os.Rename(temporary, target); err != nil {
		_ = os.Remove(temporary)
		return errors.New("无法保存下载文件，请检查存储空间")
	}
	for index := 0; index < count; index++ {
		_ = os.Remove(fmt.Sprintf("%s.part%d", target, index))
		_ = os.Remove(fmt.Sprintf("%s.part%d.json", target, index))
	}
	return nil
}

func nativeDownloadValidator(header http.Header) string {
	if value := header.Get("ETag"); value != "" && !strings.HasPrefix(value, "W/") {
		return value
	}
	if value := header.Get("Last-Modified"); value != "" {
		if _, err := http.ParseTime(value); err == nil {
			return value
		}
	}
	return ""
}

func nativeDownloadRange(value string) (int64, int64, int64, bool) {
	var start, end, total int64
	if count, err := fmt.Sscanf(value, "bytes %d-%d/%d", &start, &end, &total); err != nil || count != 3 {
		return 0, 0, 0, false
	}
	return start, end, total, start >= 0 && end >= start && total > end
}

func (manager *nativeDownloads) downloadFile(ctx context.Context, address, referer, target string, key bool, progress func(int64, int64)) (int64, error) {
	var metadata nativeDownloadFileState
	if data, err := os.ReadFile(target + ".json"); err == nil {
		_ = json.Unmarshal(data, &metadata)
	}
	if nativeDownloadURLKey(metadata.URL) != nativeDownloadURLKey(address) {
		metadata = nativeDownloadFileState{}
	}
	if metadata.Complete {
		if info, err := os.Stat(target); err == nil && info.Size() == metadata.Total && info.Size() > 0 && (!key || info.Size() == 16) {
			progress(info.Size(), info.Size())
			return info.Size(), nil
		}
	}
	partial := target + ".part"
	offset := int64(0)
	if metadata.Validator != "" && !key {
		if info, err := os.Stat(partial); err == nil && info.Size() > 0 && (metadata.Total <= 0 || info.Size() <= metadata.Total) {
			offset = info.Size()
		}
	}
	const maxAttempts = 4
	var lastErr error
	for attempt := 0; attempt < maxAttempts; attempt++ {
		if attempt > 0 {
			wait := time.Duration(1<<(attempt-1)) * time.Second
			timer := time.NewTimer(wait)
			select {
			case <-ctx.Done():
				timer.Stop()
				return 0, ctx.Err()
			case <-timer.C:
			}
		}
		size, changed, err := manager.downloadFileAttempt(ctx, address, referer, target, key, offset, metadata, progress)
		if changed {
			offset, metadata = 0, nativeDownloadFileState{}
			lastErr = nil
			continue
		}
		if err == nil {
			return size, nil
		}
		if !retryableDownloadError(err) || errors.Is(err, errNativeDownloadIncomplete) {
			return 0, err
		}
		lastErr = err
	}
	if lastErr != nil {
		return 0, lastErr
	}
	return 0, errors.New("服务器无法恢复下载，请重试")
}

func (manager *nativeDownloads) downloadFileAttempt(ctx context.Context, address, referer, target string, key bool, offset int64, old nativeDownloadFileState, progress func(int64, int64)) (int64, bool, error) {
	if !IsProviderHTTPMediaURL(address) {
		return 0, false, errors.New("媒体下载地址无效")
	}
	requestCtx, cancel := context.WithCancel(ctx)
	defer cancel()
	inactivity := time.AfterFunc(30*time.Second, cancel)
	defer inactivity.Stop()
	request, err := http.NewRequestWithContext(requestCtx, http.MethodGet, address, nil)
	if err != nil {
		return 0, false, err
	}
	request.Header.Set("User-Agent", UserAgent)
	request.Header.Set("Referer", referer)
	request.Header.Set("Accept-Encoding", "identity")
	if offset > 0 {
		request.Header.Set("Range", fmt.Sprintf("bytes=%d-", offset))
		request.Header.Set("If-Range", old.Validator)
	}
	client := *manager.engine.downloader.client
	client.Timeout = 0
	response, err := manager.engine.downloader.doMediaRequestWithClient(request, &client)
	if err != nil {
		if ctx.Err() != nil {
			return 0, false, ctx.Err()
		}
		if requestCtx.Err() != nil {
			return 0, false, errors.New("下载连接 60 秒没有响应，请检查网络后继续")
		}
		var transport *url.Error
		if errors.As(err, &transport) {
			return 0, false, fmt.Errorf("下载连接失败：%w", transport.Err)
		}
		return 0, false, err
	}
	defer response.Body.Close()
	if offset > 0 && (response.StatusCode == http.StatusRequestedRangeNotSatisfiable || response.StatusCode == http.StatusPreconditionFailed) {
		return 0, true, nil
	}
	if response.StatusCode != http.StatusOK && response.StatusCode != http.StatusPartialContent {
		return 0, false, nativeDownloadError(response.StatusCode)
	}
	if encoding := response.Header.Get("Content-Encoding"); encoding != "" && encoding != "identity" {
		return 0, false, errors.New("服务器返回了压缩媒体响应，无法安全续传")
	}
	contentType := strings.ToLower(response.Header.Get("Content-Type"))
	if !key && (strings.Contains(contentType, "text/html") || strings.Contains(contentType, "application/json")) {
		return 0, false, fmt.Errorf("下载地址返回的类型是 %s，不是视频，请刷新下载地址后重试", Truncate(contentType, 64))
	}
	total := response.ContentLength
	validator := nativeDownloadValidator(response.Header)
	if offset > 0 && validator != "" && validator != old.Validator {
		return offset, true, nil
	}
	if response.StatusCode == http.StatusOK {
		if offset > 0 && old.Total > 0 && total >= 0 && old.Total != total {
			return offset, true, nil
		}
		offset = 0
	}
	if response.StatusCode == http.StatusPartialContent {
		start, end, full, valid := nativeDownloadRange(response.Header.Get("Content-Range"))
		if !valid || start != offset || (response.ContentLength >= 0 && response.ContentLength != end-start+1) {
			return 0, false, errors.New("服务器返回的续传范围不正确，已停止下载")
		}
		if offset > 0 && old.Total > 0 && old.Total != full {
			return offset, true, nil
		}
		if offset > 0 && validator == "" {
			validator = old.Validator
		}
		total = full
	}
	if key && (total > 64 || offset > 0) {
		return 0, false, errors.New("视频密钥格式无效")
	}
	metadata := nativeDownloadFileState{URL: address, Validator: validator, Total: total}
	encoded, _ := json.Marshal(metadata)
	if err := nativeDownloadWrite(target+".json", encoded); err != nil {
		return 0, false, err
	}
	flags := os.O_CREATE | os.O_WRONLY
	if offset == 0 {
		flags |= os.O_TRUNC
	} else {
		flags |= os.O_APPEND
	}
	file, err := os.OpenFile(target+".part", flags, 0600)
	if err != nil {
		return 0, false, errors.New("无法写入下载文件，请检查存储空间")
	}
	received := offset
	buffer := make([]byte, 64<<10)
	for {
		n, readErr := response.Body.Read(buffer)
		if n > 0 {
			if key && received+int64(n) > 64 {
				err = errors.New("视频密钥过大")
				break
			}
			written, writeErr := file.Write(buffer[:n])
			received += int64(written)
			if writeErr != nil || written != n {
				err = errors.New("写入下载文件失败，请检查剩余空间")
				break
			}
			inactivity.Reset(30 * time.Second)
			progress(received, total)
			if waitErr := manager.rate.wait(ctx, written); waitErr != nil {
				err = waitErr
				break
			}
		}
		if readErr != nil {
			if readErr != io.EOF {
				err = errNativeDownloadIncomplete
			}
			break
		}
	}
	if err == nil {
		err = requestCtx.Err()
	}
	if err == nil && (received == 0 || (total >= 0 && received != total)) {
		err = errNativeDownloadIncomplete
	}
	if err == nil && key && received != 16 {
		err = errors.New("视频密钥长度无效")
	}
	if err == nil {
		err = file.Sync()
	}
	closeErr := file.Close()
	if err != nil {
		metadata.Received = received
		encoded, _ = json.Marshal(metadata)
		_ = nativeDownloadWrite(target+".json", encoded)
		return received, false, err
	}
	if closeErr != nil {
		metadata.Received = received
		encoded, _ = json.Marshal(metadata)
		_ = nativeDownloadWrite(target+".json", encoded)
		return received, false, closeErr
	}
	if err = os.Rename(target+".part", target); err != nil {
		return received, false, err
	}
	metadata.Complete, metadata.Total = true, received
	encoded, _ = json.Marshal(metadata)
	if err = nativeDownloadWrite(target+".json", encoded); err != nil {
		return received, false, err
	}
	return received, false, nil
}

func (manager *nativeDownloads) downloadPlaylist(ctx context.Context, address, referer, rule string) (string, string, error) {
	return manager.engine.downloader.fetchMediaPlaylist(ctx, address, referer, rule)
}
