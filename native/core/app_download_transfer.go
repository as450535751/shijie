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
	"path/filepath"
	"strconv"
	"strings"
	"time"
)

type nativeDownloadAsset struct {
	address string
	name    string
	data    []byte
	key     bool
}

type nativeDownloadBundle struct {
	assets    []nativeDownloadAsset
	playlists map[string][]byte
	quality   int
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
	bundle := nativeDownloadBundle{quality: media.Quality, playlists: map[string][]byte{}}
	parsed, err := url.Parse(media.URL)
	if err != nil || !IsProviderHTTPMediaURL(media.URL) {
		return nativeDownloadResult{}, errors.New("下载地址无效")
	}
	hls := media.Playlist != "" || strings.HasSuffix(strings.ToLower(parsed.Path), ".m3u8")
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
	identity := entry + "\x00" + media.URL + "\x00" + hex.EncodeToString(media.CENCKey) + "\x00" + strconv.Itoa(bundle.quality)
	if hls {
		for _, asset := range bundle.assets {
			identity += "\x00" + asset.address + "\x00" + string(asset.data)
		}
		encoded, _ := json.Marshal(bundle.playlists)
		identity += "\x00" + string(encoded)
	}
	fingerprint := sha256.Sum256([]byte(identity))
	fingerprintHex := hex.EncodeToString(fingerprint[:])
	marker := filepath.Join(directory, ".bundle")
	previous, _ := os.ReadFile(marker)
	if len(previous) > 0 && string(previous) != fingerprintHex {
		if err := os.RemoveAll(directory); err != nil {
			return nativeDownloadResult{}, errors.New("无法替换旧的下载文件")
		}
	}
	if err := os.MkdirAll(directory, 0700); err != nil {
		return nativeDownloadResult{}, errors.New("无法创建下载文件，请检查存储空间")
	}
	if err := nativeDownloadWrite(marker, []byte(fingerprintHex)); err != nil {
		return nativeDownloadResult{}, err
	}
	progress := manager.loadProgress(directory, entry, fingerprintHex, bundle.quality)
	if progress.Entry != entry || progress.Fingerprint != fingerprintHex {
		progress = nativeDownloadProgress{Entry: entry, Fingerprint: fingerprintHex, Quality: bundle.quality, Assets: map[string]*nativeDownloadAssetProgress{}}
	}
	if !hls {
		asset := bundle.assets[0]
		size, err := manager.downloadFileChunked(ctx, job.ID, asset.address, media.Referer, filepath.Join(directory, asset.name), progress, func(received, total int64) {
			manager.progress(job.ID, received, total, 0)
		})
		if err != nil {
			return nativeDownloadResult{}, err
		}
		manager.progress(job.ID, size, size, 1)
		_ = manager.saveProgress(directory, progress)
		return nativeDownloadResult{file: entry, key: hex.EncodeToString(media.CENCKey), quality: bundle.quality}, nil
	}
	var completedBytes int64
	for index, asset := range bundle.assets {
		if err := ctx.Err(); err != nil {
			return nativeDownloadResult{}, err
		}
		target := filepath.Join(directory, asset.name)
		state := progress.Assets[asset.name]
		if state == nil {
			state = &nativeDownloadAssetProgress{URL: asset.address}
			progress.Assets[asset.name] = state
		}
		var size int64
		if asset.data != nil {
			err = nativeDownloadWrite(target, asset.data)
			size = int64(len(asset.data))
			state.Received, state.Total, state.Complete = size, size, true
		} else if state.Complete && state.Received > 0 {
			if info, statErr := os.Stat(target); statErr == nil && info.Size() == state.Received && info.Size() > 0 {
				size = state.Received
				err = nil
			} else {
				state.Received, state.Complete = 0, false
			}
		}
		if err == nil && size == 0 && asset.data == nil {
			size, err = manager.downloadFile(ctx, asset.address, media.Referer, target, asset.key, func(received, total int64) {
				segmentProgress := 0.0
				if total > 0 {
					segmentProgress = min(1, float64(received)/float64(total))
				}
				overall := (float64(index) + segmentProgress) / float64(len(bundle.assets))
				manager.progress(job.ID, completedBytes+received, 0, overall)
			})
			if err == nil {
				state.Received, state.Total, state.Complete = size, size, true
			}
		}
		if err != nil {
			return nativeDownloadResult{}, err
		}
		completedBytes += size
		manager.progress(job.ID, completedBytes, 0, float64(index+1)/float64(len(bundle.assets)))
		if err := manager.saveProgress(directory, progress); err != nil {
			return nativeDownloadResult{}, err
		}
	}
	if err := ctx.Err(); err != nil {
		return nativeDownloadResult{}, err
	}
	for name, body := range bundle.playlists {
		if err := nativeDownloadWrite(filepath.Join(directory, name), body); err != nil {
			return nativeDownloadResult{}, err
		}
	}
	manager.progress(job.ID, completedBytes, completedBytes, 1)
	return nativeDownloadResult{file: entry, key: hex.EncodeToString(media.CENCKey), quality: bundle.quality}, nil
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

func (manager *nativeDownloads) downloadFileChunked(ctx context.Context, jobID, address, referer, target string, progress nativeDownloadProgress, onProgress func(int64, int64)) (int64, error) {
	name := filepath.Base(target)
	asset := progress.Assets[name]
	if asset == nil || asset.URL != address {
		asset = &nativeDownloadAssetProgress{URL: address}
		progress.Assets[name] = asset
	}
	if asset.Total <= 0 || asset.URL != address {
		asset.Received, asset.Complete, asset.Chunk = 0, false, -1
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
	response, err := manager.engine.downloader.doMediaRequestWithClient(request, &client)
	if err != nil {
		return 0, manager.chunkDownloadError(requestCtx, err)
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
		start, _, full, valid := nativeDownloadRange(response.Header.Get("Content-Range"))
		if !valid || start != 0 || full <= 0 {
			return 0, errors.New("服务器返回的分块范围不正确，已停止下载")
		}
		total = full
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
		if hasRange {
			if info, statErr := os.Stat(part); statErr == nil && info.Size() == expected {
				if data, readErr := os.ReadFile(part + ".json"); readErr == nil {
					_ = json.Unmarshal(data, &metadata)
				}
				if metadata.URL == address && metadata.Chunk == index && metadata.Complete && metadata.Total == total && metadata.Received == expected && metadata.Validator == validator {
					completedBytes += expected
					onProgress(completedBytes, total)
					continue
				}
			}
		}
		metadata = nativeDownloadFileState{URL: address, Validator: validator, Total: total, Chunk: index}
		if data, readErr := os.ReadFile(part + ".json"); readErr == nil {
			_ = json.Unmarshal(data, &metadata)
		}
		if metadata.URL != address || metadata.Chunk != index || metadata.Total != total {
			metadata = nativeDownloadFileState{URL: address, Validator: validator, Total: total, Chunk: index}
		}
		encoded, _ := json.Marshal(metadata)
		if err := nativeDownloadWrite(part+".json", encoded); err != nil {
			return completedBytes, err
		}
		size, err := manager.downloadChunk(requestCtx, address, referer, part, start, end, total, hasRange, func(received int64) {
			onProgress(completedBytes+received, total)
		})
		if err != nil {
			return completedBytes, err
		}
		completedBytes += size
		metadata.Received, metadata.Complete = size, true
		encoded, _ = json.Marshal(metadata)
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

func (manager *nativeDownloads) downloadChunk(ctx context.Context, address, referer, part string, start, end, total int64, hasRange bool, onProgress func(int64)) (int64, error) {
	offset := int64(0)
	expected := int64(0)
	if hasRange {
		expected = end - start + 1
		if info, err := os.Stat(part); err == nil && info.Size() > 0 && info.Size() < expected {
			offset = info.Size()
		}
	}
	request, err := http.NewRequestWithContext(ctx, http.MethodGet, address, nil)
	if err != nil {
		return offset, err
	}
	request.Header.Set("User-Agent", UserAgent)
	request.Header.Set("Referer", referer)
	request.Header.Set("Accept-Encoding", "identity")
	if hasRange {
		request.Header.Set("Range", fmt.Sprintf("bytes=%d-%d", start+offset, end))
	}
	cancelChunk := make(chan struct{})
	request.Cancel = cancelChunk
	inactivity := time.AfterFunc(30*time.Second, func() { close(cancelChunk) })
	defer inactivity.Stop()
	response, err := manager.engine.downloader.doMediaRequestWithClient(request, manager.engine.downloader.client)
	if err != nil {
		return offset, manager.chunkDownloadError(ctx, err)
	}
	defer response.Body.Close()
	if response.StatusCode == http.StatusRequestedRangeNotSatisfiable {
		return offset, errors.New("服务器无法恢复该分块的下载")
	}
	if response.StatusCode != http.StatusPartialContent && response.StatusCode != http.StatusOK {
		return offset, nativeDownloadError(response.StatusCode)
	}
	if encoding := response.Header.Get("Content-Encoding"); encoding != "" && encoding != "identity" {
		return offset, errors.New("服务器返回了压缩媒体响应，无法安全续传")
	}
	if hasRange && response.StatusCode == http.StatusPartialContent {
		rangeStart, rangeEnd, full, valid := nativeDownloadRange(response.Header.Get("Content-Range"))
		if !valid || rangeStart != start+offset || (full > 0 && full != total) {
			return offset, errors.New("服务器返回的分块范围不正确，已停止下载")
		}
		if rangeEnd != end {
			return offset, errors.New("服务器返回的分块范围不正确，已停止下载")
		}
	} else {
		offset = 0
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
	received := offset
	buffer := make([]byte, 64<<10)
	for {
		n, readErr := response.Body.Read(buffer)
		if n > 0 {
			written, writeErr := file.Write(buffer[:n])
			received += int64(written)
			if writeErr != nil || written != n {
				err = errors.New("写入下载文件失败，请检查剩余空间")
				break
			}
			inactivity.Reset(30 * time.Second)
			onProgress(received)
		}
		if readErr != nil {
			if readErr != io.EOF {
				err = errors.New("媒体文件未接收完整，点击继续下载")
			}
			break
		}
	}
	if err == nil {
		err = ctx.Err()
	}
	closeErr := file.Close()
	if err != nil {
		return received, err
	}
	if closeErr != nil {
		return received, closeErr
	}
	if hasRange && received != expected {
		return received, errors.New("媒体文件未接收完整，点击继续下载")
	}
	return received, nil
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
	if metadata.URL != address {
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
	for attempt := 0; attempt < 2; attempt++ {
		size, restart, err := manager.downloadFileAttempt(ctx, address, referer, target, key, offset, metadata, progress)
		if !restart {
			return size, err
		}
		offset, metadata = 0, nativeDownloadFileState{}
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
			return 0, false, errors.New("下载连接 30 秒没有响应，请检查网络后继续")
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
	if response.StatusCode == http.StatusOK {
		offset = 0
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
	if response.StatusCode == http.StatusPartialContent {
		start, end, full, valid := nativeDownloadRange(response.Header.Get("Content-Range"))
		if !valid || start != offset || (response.ContentLength >= 0 && response.ContentLength != end-start+1) {
			return 0, false, errors.New("服务器返回的续传范围不正确，已停止下载")
		}
		if offset > 0 && ((validator != "" && validator != old.Validator) || (old.Total > 0 && old.Total != full)) {
			return 0, true, nil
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
		}
		if readErr != nil {
			if readErr != io.EOF {
				err = errors.New("媒体文件未接收完整，点击继续下载")
			}
			break
		}
	}
	if err == nil {
		err = requestCtx.Err()
	}
	if err == nil && (received == 0 || (total >= 0 && received != total)) {
		err = errors.New("媒体文件未接收完整，点击继续下载")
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

func (manager *nativeDownloads) downloadPlaylist(ctx context.Context, address, referer string) (string, string, error) {
	return manager.engine.downloader.fetchMediaPlaylist(ctx, address, referer)
}
