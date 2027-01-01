package core

import (
	"bytes"
	"context"
	"crypto/aes"
	"crypto/cipher"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"mime"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"time"
)

const nativeCoverMaxBytes = 20 << 20
const nativeCoverCacheBytes = 256 << 20
const nativeCoverCacheEntries = 2000
const nativeCoverTTL = 30 * 24 * time.Hour
const nativeCoverFailureCooldown = time.Minute

var nativeCoverDownloadTimeout = 40 * time.Second

var errCoverUnavailableCooldown = errors.New("海报加载失败，稍后自动重试")

var errInvalidLegacyCover = errors.New("海报解码失败：站源未返回有效海报")

type nativeCoverEntry struct {
	size      int64
	thumbSize int64
	updatedAt time.Time
	usedAt    time.Time
	retryAt   time.Time
}

type nativeCoverCall struct {
	done       chan struct{}
	path       string
	err        error
	cancel     context.CancelFunc
	waiters    int
	background bool
}

type coverValidators struct {
	ETag         string
	LastModified string
}

type coverDownload struct {
	data        []byte
	validators  coverValidators
	notModified bool
}

type coverFetchRequest struct {
	queued    time.Duration
	dramaID   string
	source    string
	address   *url.URL
	referer   string
	headers   coverRequestHeaders
	kind      string
	transform imageTransformProvider
}

var (
	coverAESBlock, _    = aes.NewCipher([]byte("f5d965df75336270"))
	coverAESIV          = []byte("97b60394abc2fbe1")
	coverAESECBBlock, _ = aes.NewCipher([]byte("525202f9149e061d"))
	coverXORKey         = []byte("2019ysapp7527")
)

type nativeCoverCache struct {
	directory   string
	downloader  *Downloader
	mu          sync.Mutex
	entries     map[string]nativeCoverEntry
	pending     map[string]*nativeCoverCall
	refreshing  bool
	slots       chan struct{}
	thumbSlots  chan struct{}
	repairSlots chan struct{}
	repairs     map[nativeCoverRepairKey]*nativeCoverRepair
	failed      map[string]time.Time
	size        int64
	limit       int64
}

func newNativeCoverCache(directory string, downloader *Downloader) *nativeCoverCache {
	cache := &nativeCoverCache{
		directory: filepath.Join(directory, "covers-v1"), downloader: downloader,
		entries: map[string]nativeCoverEntry{}, pending: map[string]*nativeCoverCall{},
		slots: make(chan struct{}, 4), thumbSlots: make(chan struct{}, 2), limit: nativeCoverCacheBytes,
		repairSlots: make(chan struct{}, 1), repairs: map[nativeCoverRepairKey]*nativeCoverRepair{},
		failed: map[string]time.Time{},
	}
	files, _ := os.ReadDir(cache.directory)
	for _, file := range files {
		if strings.HasPrefix(file.Name(), ".decode-") && !file.IsDir() {
			if info, err := file.Info(); err == nil && time.Since(info.ModTime()) > time.Hour {
				_ = os.Remove(filepath.Join(cache.directory, file.Name()))
			}
		}
		key, valid := strings.CutSuffix(file.Name(), ".img")
		if !valid || len(key) != 64 || file.IsDir() {
			continue
		}
		if _, err := hex.DecodeString(key); err != nil {
			continue
		}
		info, err := file.Info()
		if err != nil || !info.Mode().IsRegular() || info.Size() <= 0 || info.Size() > nativeCoverMaxBytes {
			continue
		}
		entry := nativeCoverEntry{size: info.Size(), updatedAt: info.ModTime(), usedAt: info.ModTime()}
		if thumb, err := os.Stat(filepath.Join(cache.directory, key+".img.thumb")); err == nil && thumb.Mode().IsRegular() {
			entry.thumbSize = thumb.Size()
		}
		cache.entries[key] = entry
		cache.size += entry.size + entry.thumbSize
	}
	cache.prune("")
	return cache
}

func nativeCoverReferer(downloader *Downloader, source, address string) string {
	if p, ok := downloader.provider(source); ok {
		if referer, ok := providerAs[CoverRefererProvider](p); ok {
			return referer.CoverReferer(address)
		}
	}
	return downloader.providerBaseURL(source) + "/"
}

func ValidNativeCoverURL(address *url.URL) bool {
	return address != nil && (address.Scheme == "https" || address.Scheme == "http") && address.Hostname() != "" && address.User == nil
}

func (cache *nativeCoverCache) loadAddress(ctx context.Context, drama LibraryDrama, force bool) (string, error) {
	address, headers := parseNativeCoverAddress(cache.downloader.repairCover(drama))
	if address == nil {
		return "", errors.New("海报地址无效")
	}
	source := canonicalProviderSource(drama.Source)
	if source == "" {
		source = SourceFromDramaID(drama.ID)
	}
	return cache.loadImage(ctx, coverFetchRequest{
		dramaID: drama.ID, source: source, address: address, kind: "cover",
		referer:   nativeCoverReferer(cache.downloader, source, address.String()),
		headers:   headers,
		transform: cache.imageTransformFor(source),
	}, force)
}

func (cache *nativeCoverCache) imageTransformFor(source string) imageTransformProvider {
	p, ok := cache.downloader.provider(source)
	if !ok {
		return nil
	}
	if transform, ok := providerAs[imageTransformProvider](p); ok {
		return transform
	}
	return nil
}

func (cache *nativeCoverCache) loadImage(ctx context.Context, request coverFetchRequest, force bool) (string, error) {
	identity := request.source + "\x00" + request.address.String() + "\x00" + request.referer
	if request.headers != (coverRequestHeaders{}) {
		identity += "\x00cover-request-headers\x00" + request.headers.suffix()
	}
	if request.transform != nil {
		revision := request.transform.imageTransformRevision()
		identity += "\x00image-transform-v1\x00" + request.kind + "\x00" + hex.EncodeToString(revision[:])
	}
	digest := sha256.Sum256([]byte(identity))
	key := hex.EncodeToString(digest[:])
	path := filepath.Join(cache.directory, key+".img")
	cache.mu.Lock()
	stale := false
	if entry, found := cache.entries[key]; found {
		if info, err := os.Stat(path); err == nil && info.Mode().IsRegular() && info.Size() == entry.size {
			entry.usedAt = time.Now()
			cache.entries[key] = entry
			age := time.Since(entry.updatedAt)
			if !force && age >= 0 && age < nativeCoverTTL {
				cache.mu.Unlock()
				return path, nil
			}
			stale = !force && request.transform == nil
			if stale && (time.Now().Before(entry.retryAt) || cache.refreshing ||
				len(cache.slots) >= cap(cache.slots)-1) {
				cache.mu.Unlock()
				return path, nil
			}
		} else {
			delete(cache.entries, key)
			cache.size -= entry.size + entry.thumbSize
			_ = os.Remove(path + ".thumb")
		}
	}
	if !force {
		if until, found := cache.failed[key]; found && time.Now().Before(until) {
			cache.mu.Unlock()
			return "", errCoverUnavailableCooldown
		}
	}
	call := cache.pending[key]
	if call == nil {
		if len(cache.pending) >= 256 {
			cache.mu.Unlock()
			if stale {
				return path, nil
			}
			return "", errors.New("海报正在加载，请稍后重试")
		}
		if stale {
			select {
			case cache.slots <- struct{}{}:
				cache.refreshing = true
			default:
				cache.mu.Unlock()
				return path, nil
			}
		}
		var work context.Context
		var cancel context.CancelFunc
		if stale {
			work, cancel = context.WithTimeout(withProxySource(context.Background(), request.source), nativeCoverDownloadTimeout)
		} else {
			work, cancel = context.WithCancel(withProxySource(context.Background(), request.source))
		}
		call = &nativeCoverCall{done: make(chan struct{}), cancel: cancel, background: stale}
		cache.pending[key] = call
		go cache.fetch(work, key, request, call)
	}
	if stale {
		cache.mu.Unlock()
		return path, nil
	}
	call.waiters++
	cache.mu.Unlock()
	select {
	case <-ctx.Done():
		cache.mu.Lock()
		call.waiters--
		if !call.background && call.waiters == 0 && cache.pending[key] == call {
			delete(cache.pending, key)
			call.cancel()
		}
		cache.mu.Unlock()
		return "", ctx.Err()
	case <-call.done:
		return call.path, call.err
	}
}

func (cache *nativeCoverCache) fetch(ctx context.Context, key string, request coverFetchRequest, call *nativeCoverCall) {
	defer call.cancel()
	path := filepath.Join(cache.directory, key+".img")
	var validators coverValidators
	if call.background && request.transform == nil {
		if data, err := os.ReadFile(path + ".validators"); err == nil {
			_ = json.Unmarshal(data, &validators)
		}
	}
	var downloaded coverDownload
	var err error
	if call.background {
		downloaded, err = cache.download(ctx, request, validators)
		<-cache.slots
	} else {
		start := time.Now()
		select {
		case cache.slots <- struct{}{}:
			request.queued = time.Since(start)
			downloadCtx, cancelDownload := context.WithTimeout(ctx, nativeCoverDownloadTimeout)
			defer cancelDownload()
			downloaded, err = cache.download(downloadCtx, request, validators)
			<-cache.slots
		case <-ctx.Done():
			err = ctx.Err()
		}
	}
	cache.mu.Lock()
	defer cache.mu.Unlock()
	defer close(call.done)
	if call.background {
		cache.refreshing = false
	}
	if cache.pending[key] != call {
		call.err = context.Canceled
		return
	}
	delete(cache.pending, key)
	if err == nil {
		err = ctx.Err()
	}
	now := time.Now()
	if err == nil && downloaded.notModified {
		err = os.Chtimes(path, now, now)
		if err == nil {
			entry := cache.entries[key]
			entry.updatedAt = now
			if entry.thumbSize != 0 {
				_ = os.Chtimes(path+".thumb", now, now)
			}
			cache.entries[key] = entry
			call.path = path
		}
	} else if err == nil && downloaded.data == nil {
		cache.removeImage(key)
	} else if err == nil {
		err = writeNativeCacheFile(path, downloaded.data)
		if err == nil {
			previous := cache.entries[key]
			cache.size -= previous.size + previous.thumbSize
			_ = os.Remove(path + ".thumb")
			cache.entries[key] = nativeCoverEntry{size: int64(len(downloaded.data)), updatedAt: now, usedAt: now}
			cache.size += int64(len(downloaded.data))
			if downloaded.validators == (coverValidators{}) {
				_ = os.Remove(path + ".validators")
			} else if data, encodeErr := json.Marshal(downloaded.validators); encodeErr == nil {
				_ = writeNativeCacheFile(path+".validators", data)
			}
			cache.prune(key)
			call.path = path
		}
	}
	if call.background && err != nil {
		if entry, ok := cache.entries[key]; ok {
			entry.retryAt = now.Add(2 * time.Minute)
			cache.entries[key] = entry
		}
	}
	if err == nil {
		delete(cache.failed, key)
	} else if !errors.Is(err, context.Canceled) {
		pruneNativeCoverFailures(cache, now)
		cache.failed[key] = now.Add(nativeCoverFailureCooldown)
	}
	call.err = err
	if err != nil && !errors.Is(err, context.Canceled) {
		code := sourceErrorCode(err)
		switch {
		case errors.Is(err, errInvalidImageTransform):
			code = "cover_transform_invalid"
		case errors.Is(err, errInvalidTransformedImage), errors.Is(err, errInvalidLegacyCover):
			code = "cover_decode"
		}
		cache.downloader.recordDiagnostic(diagnosticEvent{
			Event: "cover_failed", Source: request.source, DramaID: request.dramaID, Code: code, Message: err.Error(),
		})
	}
}

func pruneNativeCoverFailures(cache *nativeCoverCache, now time.Time) {
	if len(cache.failed) < 512 {
		return
	}
	for key, until := range cache.failed {
		if !now.Before(until) {
			delete(cache.failed, key)
		}
	}
}

func (cache *nativeCoverCache) download(ctx context.Context, imageRequest coverFetchRequest, validators coverValidators) (coverDownload, error) {
	address, referer := imageRequest.address.String(), imageRequest.referer
	var decoder imageTransformDecoder
	if imageRequest.transform != nil {
		transform, err := imageRequest.transform.imageTransform(ctx, imageRequest.kind, address)
		if err != nil {
			return coverDownload{}, err
		}
		if transform != nil {
			decoder, err = transform.decoder()
			if err != nil {
				return coverDownload{}, err
			}
		}
	}
	if imageRequest.kind != "cover" && decoder == nil {
		return coverDownload{}, nil
	}
	ctx = context.WithValue(ctx, nativeCoverNetworkKey{}, true)
	headers := imageRequest.headers
	if headers.userAgent != "" || headers.cookie != "" {
		ctx = context.WithValue(ctx, coverBrowserRequestKey{}, coverBrowserRequest{
			address: imageRequest.address, userAgent: headers.userAgent, hasCookie: headers.cookie != "",
		})
	}
	request, err := http.NewRequestWithContext(ctx, http.MethodGet, address, nil)
	if err != nil {
		return coverDownload{}, err
	}
	if decoder != nil && !imageRequest.transform.allowsImageAddress(request.URL) {
		return coverDownload{}, errors.New("模块清单未声明访问图片地址")
	}
	request.Header.Set("User-Agent", FirstNonEmpty(headers.userAgent, UserAgent))
	request.Header.Set("Referer", FirstNonEmpty(headers.referer, referer))
	if headers.cookie != "" {
		request.Header.Set("Cookie", headers.cookie)
	}
	if headers.origin != "" {
		request.Header.Set("Origin", headers.origin)
	}
	request.Header.Set("Accept", "image/webp,image/jpeg,image/png,image/gif,*/*;q=0.5")
	request.Header.Set("Sec-Fetch-Mode", "no-cors")
	request.Header.Set("Sec-Fetch-Dest", "image")
	if validators.ETag != "" {
		request.Header.Set("If-None-Match", validators.ETag)
	}
	if validators.LastModified != "" {
		request.Header.Set("If-Modified-Since", validators.LastModified)
	}
	client := *cache.downloader.client
	if decoder != nil || headers.cookie != "" {
		client.Jar = nil
	}
	client.CheckRedirect = func(request *http.Request, via []*http.Request) error {
		if len(via) >= 5 || !ValidNativeCoverURL(request.URL) {
			return errors.New("海报重定向地址无效")
		}
		request.Header.Del("If-None-Match")
		request.Header.Del("If-Modified-Since")
		sameOrigin := sameCoverOrigin(via[0].URL, request.URL)
		if !sameOrigin {
			if headers.userAgent != "" {
				request.Header.Set("User-Agent", UserAgent)
			}
			if headers.cookie != "" {
				request.Header.Del("Cookie")
			}
			if headers.origin != "" {
				request.Header.Del("Origin")
			}
		}
		if decoder == nil {
			redirectReferer := referer
			if sameOrigin {
				redirectReferer = FirstNonEmpty(headers.referer, referer)
			}
			request.Header.Set("Referer", redirectReferer)
			return nil
		}
		previous := via[len(via)-1]
		if !imageRequest.transform.allowsImageAddress(request.URL) ||
			previous.URL.Scheme == "https" && request.URL.Scheme != "https" {
			return errors.New("图片重定向地址未获允许")
		}
		switch {
		case sameOrigin && headers.referer != "":
			request.Header.Set("Referer", headers.referer)
		case sameCoverOrigin(previous.URL, request.URL):
			request.Header.Set("Referer", previous.Header.Get("Referer"))
		default:
			request.Header.Del("Referer")
		}
		return nil
	}
	response, err := cache.downloader.timedRequest(&client, request, "cover", imageRequest.queued)
	if err != nil && headers.cookie == "" && isCoverCertificateFailure(err) {
		if lenient := cache.downloader.coverLenientClient(); lenient != nil {
			lenient.CheckRedirect = client.CheckRedirect
			response, err = lenient.Do(request.Clone(request.Context()))
		}
	}
	if err != nil {
		return coverDownload{}, fmt.Errorf("%s 海报请求失败：%w", request.URL.Hostname(), classifyTransportFailure(err))
	}
	defer response.Body.Close()
	failure := inspectSourceResponse(response, nil)
	if failure.blocked() {
		return coverDownload{}, failure
	}
	if response.StatusCode == http.StatusNotModified &&
		(validators != (coverValidators{})) &&
		response.Request != nil && response.Request.URL.String() == address {
		return coverDownload{notModified: true}, nil
	}
	if response.StatusCode != http.StatusOK {
		prefix, _ := io.ReadAll(io.LimitReader(response.Body, 64<<10))
		failure = inspectSourceResponse(response, prefix)
		if failure.code == "" {
			failure.code = "cover_http"
		}
		return coverDownload{}, fmt.Errorf("海报请求失败：%w", failure)
	}
	if response.ContentLength > nativeCoverMaxBytes {
		return coverDownload{}, errors.New("海报文件过大")
	}
	data, err := io.ReadAll(io.LimitReader(response.Body, nativeCoverMaxBytes+1))
	if err != nil {
		return coverDownload{}, err
	}
	if len(data) > nativeCoverMaxBytes {
		return coverDownload{}, errors.New("海报文件过大")
	}
	if !nativeIsCoverImage(data) {
		failure = inspectSourceResponse(response, data)
		if failure.blocked() {
			return coverDownload{}, failure
		}
		if isHTMLCoverResponse(response.Header.Get("Content-Type"), data) {
			failure.code = "cover_html"
			failure.reason = "海报地址返回了 HTML 页面"
			return coverDownload{}, failure
		}
	}
	if decoder != nil {
		data, err = decoder.validatedImage(data)
		if err != nil {
			return coverDownload{}, err
		}
	} else {
		data = nativeDecodeCover(data)
		if !nativeIsCoverImage(data) {
			return coverDownload{}, errInvalidLegacyCover
		}
	}
	result := coverDownload{data: data}
	if imageRequest.transform == nil && response.Request != nil && response.Request.URL.String() == address {
		for _, pair := range []struct {
			name string
			dst  *string
		}{
			{"ETag", &result.validators.ETag}, {"Last-Modified", &result.validators.LastModified},
		} {
			if value := response.Header.Get(pair.name); len(value) <= 1024 {
				*pair.dst = value
			}
		}
	}
	return result, nil
}

func isHTMLCoverResponse(contentType string, data []byte) bool {
	prefix := bytes.TrimSpace(data[:min(len(data), 512)])
	prefix = bytes.TrimSpace(bytes.TrimPrefix(prefix, []byte("\xef\xbb\xbf")))
	if len(prefix) == 0 || prefix[0] != '<' {
		return false
	}
	mediaType, _, _ := mime.ParseMediaType(contentType)
	return mediaType == "text/html" || mediaType == "application/xhtml+xml" ||
		strings.HasPrefix(http.DetectContentType(prefix), "text/html;")
}

func nativeDecodeCover(data []byte) []byte {
	if nativeIsCoverImage(data) {
		return data
	}
	if image, ok := nativeDecodeTextCover(data); ok {
		return image
	}
	encrypted := data
	if bytes.HasPrefix(encrypted, []byte("Salted__")) && len(encrypted) > 16 {
		encrypted = encrypted[16:]
	}
	if len(encrypted) > 0 {
		block, err := aes.NewCipher([]byte("f5d965df75336270"))
		if err == nil {
			plain := make([]byte, (len(encrypted)+aes.BlockSize-1)/aes.BlockSize*aes.BlockSize)
			copy(plain, encrypted)
			cipher.NewCBCDecrypter(block, []byte("97b60394abc2fbe1")).CryptBlocks(plain, plain)
			plain = plain[:len(encrypted)]
			if unpadded, err := Pkcs7Unpad(plain, aes.BlockSize); err == nil {
				plain = unpadded
			}
			if nativeIsCoverImage(plain) {
				return plain
			}
		}
	}
	if image, ok := nativeDecodeAESECBCover(data); ok {
		return image
	}
	plain := append([]byte(nil), data...)
	key := coverXORKey
	for index := 0; index < min(100, len(plain)); index++ {
		plain[index] ^= key[index%len(key)]
	}
	if nativeIsCoverImage(plain) {
		return plain
	}
	if image, ok := nativeDecodeSingleByteXORCover(data); ok {
		return image
	}
	return data
}

func nativeDecodeAESECBCover(data []byte) ([]byte, bool) {
	if coverAESECBBlock == nil || len(data) == 0 || len(data)%aes.BlockSize != 0 {
		return nil, false
	}
	var probeBuf [256]byte
	probeLen := min(len(probeBuf), len(data))
	for offset := 0; offset < probeLen; offset += aes.BlockSize {
		coverAESECBBlock.Decrypt(probeBuf[offset:offset+aes.BlockSize], data[offset:offset+aes.BlockSize])
	}
	if !nativeIsCoverImage(probeBuf[:probeLen]) {
		return nil, false
	}
	if len(data) == probeLen {
		return append([]byte(nil), probeBuf[:probeLen]...), true
	}
	plain := make([]byte, len(data))
	copy(plain[:probeLen], probeBuf[:probeLen])
	for offset := probeLen; offset < len(data); offset += aes.BlockSize {
		coverAESECBBlock.Decrypt(plain[offset:offset+aes.BlockSize], data[offset:offset+aes.BlockSize])
	}
	return plain, true
}

func nativeDecodeSingleByteXORCover(data []byte) ([]byte, bool) {
	if len(data) <= 16 {
		return nil, false
	}
	key := data[0]
	payload := data[1:]
	var header [256]byte
	probeLen := min(len(header), len(payload))
	for index := 0; index < probeLen; index++ {
		header[index] = payload[index] ^ key
	}
	if !nativeIsCoverImage(header[:probeLen]) {
		return nil, false
	}
	plain := make([]byte, len(payload))
	copy(plain, header[:probeLen])
	for index := probeLen; index < len(payload); index++ {
		plain[index] = payload[index] ^ key
	}
	return plain, true
}

func nativeDecodeTextCover(data []byte) ([]byte, bool) {
	if len(data) < 16 {
		return nil, false
	}
	for index, char := range []byte("data:") {
		if data[index]^18 != char {
			return nil, false
		}
	}
	decoded := append([]byte(nil), data...)
	for index := 0; index < min(4096, len(decoded)); index++ {
		decoded[index] ^= 18
	}
	text := string(decoded)
	comma := strings.IndexByte(text, ',')
	if comma < 0 {
		return nil, false
	}
	header := strings.ToLower(text[:comma])
	if !strings.HasPrefix(header, "data:image/") || !strings.HasSuffix(header, ";base64") {
		return nil, false
	}
	payload := strings.Map(func(char rune) rune {
		switch char {
		case ' ', '\t', '\r', '\n':
			return -1
		}
		return char
	}, text[comma+1:])
	image, err := base64.StdEncoding.DecodeString(payload)
	if err != nil {
		image, err = base64.RawStdEncoding.DecodeString(payload)
	}
	if err != nil || !nativeIsCoverImage(image) {
		return nil, false
	}
	return image, true
}

func nativeIsCoverImage(data []byte) bool {
	if isHEICImage(data) {
		return true
	}
	if bytes.HasPrefix(data, []byte{0x89, 'P', 'N', 'G', '\r', '\n', 0x1a, '\n'}) ||
		bytes.HasPrefix(data, []byte{0xff, 0xd8, 0xff}) || bytes.HasPrefix(data, []byte("GIF87a")) || bytes.HasPrefix(data, []byte("GIF89a")) {
		return true
	}
	if len(data) >= 12 && string(data[:4]) == "RIFF" && string(data[8:12]) == "WEBP" {
		return true
	}
	if len(data) >= 16 && string(data[4:8]) == "ftyp" {
		switch string(data[8:12]) {
		case "avif", "avis", "heic", "heix", "hevc", "hevx", "mif1":
			return true
		}
	}
	return false
}

func (cache *nativeCoverCache) prune(keep string) {
	if cache.size <= cache.limit && len(cache.entries) <= nativeCoverCacheEntries {
		return
	}
	keys := make([]string, 0, len(cache.entries))
	for key := range cache.entries {
		if key != keep {
			keys = append(keys, key)
		}
	}
	sort.Slice(keys, func(i, j int) bool { return cache.entries[keys[i]].usedAt.Before(cache.entries[keys[j]].usedAt) })
	for _, key := range keys {
		if cache.size <= cache.limit && len(cache.entries) <= nativeCoverCacheEntries {
			break
		}
		cache.removeImage(key)
	}
}

func (cache *nativeCoverCache) removeImage(key string) {
	entry, ok := cache.entries[key]
	if !ok {
		return
	}
	path := filepath.Join(cache.directory, key+".img")
	if err := os.Remove(path); err == nil || errors.Is(err, os.ErrNotExist) {
		cache.size -= entry.size + entry.thumbSize
		delete(cache.entries, key)
		_ = os.Remove(path + ".validators")
		_ = os.Remove(path + ".thumb")
	}
}
