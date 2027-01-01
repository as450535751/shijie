package core

import (
	"crypto/sha256"
	"encoding/binary"
	"encoding/hex"
	"encoding/json"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"time"
)

type nativeCompletedPlaybackMedia struct {
	Identity string    `json:"identity"`
	ETag     string    `json:"etag,omitempty"`
	Size     int64     `json:"size"`
	ModTime  time.Time `json:"modTime"`
}

type nativePlaybackCacheBinding struct {
	downloads   *nativeDownloads
	id          string
	owner       string
	identity    string
	identityURL string
}

type nativePlaybackMediaVersion struct {
	etag  string
	total int64
}

func nativePlaybackMediaIdentity(media ProviderMedia) string {
	media.Duration, media.Variants = 0, nil
	encoded, _ := json.Marshal(media)
	identity := sha256.Sum256(encoded)
	return hex.EncodeToString(identity[:])
}

type nativeHLSPlaybackAsset struct {
	File     string    `json:"file"`
	Address  string    `json:"address"`
	Kind     string    `json:"kind"`
	Size     int64     `json:"size"`
	Original string    `json:"original,omitempty"`
	ModTime  time.Time `json:"modTime,omitempty"`
}

type nativeHLSPlaybackRecord struct {
	Identity    string                   `json:"identity"`
	Quality     int                      `json:"quality"`
	URL         string                   `json:"url"`
	Fingerprint string                   `json:"fingerprint"`
	Assets      []nativeHLSPlaybackAsset `json:"assets"`
}

type nativeHLSPlaybackOpen struct {
	file  *os.File
	media nativeCompletedPlaybackMedia
	name  string
	size  int64
	kind  string
}

type nativeHLSPlaybackProof struct {
	URL        string
	Quality    int
	HLSKey     []byte
	CENCKey    []byte
	Transform  MediaTransform
	Credential nativeCredentialProof
}

type nativeCredentialProof struct {
	Cookie    string
	Origin    string
	Referer   string
	UserAgent string
}

func nativeHLSProof(media ProviderMedia) nativeHLSPlaybackProof {
	proof := nativeHLSPlaybackProof{
		URL: media.URL, Quality: media.Quality, HLSKey: append([]byte(nil), media.HLSKey...),
		CENCKey: append([]byte(nil), media.CENCKey...), Transform: media.MediaTransform,
	}
	if media.Credentials != nil {
		proof.Credential = nativeCredentialProof{Cookie: media.Credentials.Cookie, Origin: media.Credentials.Origin,
			Referer: media.Credentials.Referer, UserAgent: media.Credentials.UserAgent}
	}
	return proof
}

func (proof nativeHLSPlaybackProof) identity() string {
	parts := []any{proof.URL, proof.Quality, proof.HLSKey, proof.CENCKey}
	if proof.Transform != (MediaTransform{}) {
		parts = append(parts, proof.Transform.Playlist, proof.Transform.Segment)
	}
	parts = append(parts, proof.Credential.Cookie, proof.Credential.Origin, proof.Credential.Referer, proof.Credential.UserAgent)
	return sha256HexString(parts...)
}

func (record nativeHLSPlaybackRecord) hasIdentity(identity string) bool {
	return identity != "" && record.Identity == identity
}

func sha256HexString(parts ...any) string {
	hash := sha256.New()
	for _, part := range parts {
		switch value := part.(type) {
		case string:
			_, _ = hash.Write([]byte(value))
			_, _ = hash.Write([]byte{0})
		case int:
			_, _ = hash.Write([]byte(strconv.Itoa(value)))
			_, _ = hash.Write([]byte{0})
		case []byte:
			_, _ = hash.Write(value)
			_, _ = hash.Write([]byte{0})
		}
	}
	return hex.EncodeToString(hash.Sum(nil))
}

func nativeInspectCompletedMedia(filePath, identity string, asset *nativeDownloadAssetProgress) *nativeCompletedPlaybackMedia {
	if identity == "" || asset == nil || !asset.Complete || asset.Received <= 0 ||
		asset.Chunk > 0 && !nativeStrongETag(asset.Validator) {
		return nil
	}
	file, err := os.Open(filePath)
	if err != nil {
		return nil
	}
	defer file.Close()
	info, err := file.Stat()
	if err != nil || !info.Mode().IsRegular() || info.Size() != asset.Received || !nativeCompletedMP4(file, info.Size()) {
		return nil
	}
	media := &nativeCompletedPlaybackMedia{Identity: identity, Size: info.Size(), ModTime: info.ModTime()}
	if nativeStrongETag(asset.Validator) {
		media.ETag = asset.Validator
	}
	return media
}

func nativeCompletedMP4(file *os.File, size int64) bool {
	var header [16]byte
	movie, data := false, false
	offset := int64(0)
	for boxes := 0; offset < size && boxes < 4096; boxes++ {
		if _, err := file.ReadAt(header[:8], offset); err != nil {
			return false
		}
		kind := string(header[4:8])
		if offset == 0 && kind != "ftyp" {
			return false
		}
		length, headerSize := uint64(binary.BigEndian.Uint32(header[:4])), int64(8)
		switch length {
		case 0:
			length = uint64(size - offset)
		case 1:
			if _, err := file.ReadAt(header[8:], offset+8); err != nil {
				return false
			}
			length, headerSize = binary.BigEndian.Uint64(header[8:]), 16
		}
		if length < uint64(headerSize) || length > uint64(size-offset) {
			return false
		}
		switch kind {
		case "pssh", "moof":
			return false
		case "moov":
			if movie || length <= uint64(headerSize) || length > 8<<20 {
				return false
			}
			body := make([]byte, int64(length)-headerSize)
			if _, err := file.ReadAt(body, offset+headerSize); err != nil || nativeSharedMovieTracks(body, 0, len(body)) != "" {
				return false
			}
			movie = true
		case "mdat":
			data = data || length > uint64(headerSize)
		}
		offset += int64(length)
	}
	return movie && data && offset == size
}

func (record *nativeDownloadRecord) hasCompletedPlaybackMedia(identity string) bool {
	return identity != "" && (record.State == "converting" || record.State == "completed") &&
		record.File == "media.mp4" && record.Key == "" && record.Output == "" &&
		record.CompletedMedia != nil && record.CompletedMedia.Identity == identity &&
		record.Bytes > 0 && record.CompletedMedia.Size == record.Bytes
}

func (record *nativeDownloadRecord) hasCompletedHLSPlayback(identity string) bool {
	return identity != "" && (record.State == "converting" || record.State == "completed" || record.State == "failed" || record.State == "queued") &&
		record.Key == "" && record.Output == "" &&
		record.HLSPlayback != nil && record.HLSPlayback.hasIdentity(identity) && len(record.HLSPlayback.Assets) > 0
}

func (manager *nativeDownloads) currentHLSPlaybackLocked(record *nativeDownloadRecord) *nativeHLSPlaybackRecord {
	if record == nil {
		return nil
	}
	if active := manager.hlsPlayback[record.ID]; active != nil {
		return active
	}
	return record.HLSPlayback
}

func (binding nativePlaybackCacheBinding) openCompleted() (*os.File, nativeCompletedPlaybackMedia) {
	manager := binding.downloads
	if manager == nil {
		return nil, nativeCompletedPlaybackMedia{}
	}
	manager.mu.Lock()
	defer manager.mu.Unlock()
	record := manager.jobs[binding.id]
	if manager.moving || manager.loadErr != nil || record == nil || !record.hasCompletedPlaybackMedia(binding.identity) ||
		record.Origin == nativePlaybackCacheOrigin && !record.cacheOwners[binding.owner] {
		return nil, nativeCompletedPlaybackMedia{}
	}
	name, err := filepath.Rel(manager.root, filepath.Join(manager.jobDirectory(record.nativeDownloadJob), record.File))
	if err != nil || !filepath.IsLocal(name) {
		return nil, nativeCompletedPlaybackMedia{}
	}
	root, err := os.OpenRoot(manager.root)
	if err != nil {
		return nil, nativeCompletedPlaybackMedia{}
	}
	defer root.Close()
	file, err := root.Open(name)
	if err != nil {
		return nil, nativeCompletedPlaybackMedia{}
	}
	media := *record.CompletedMedia
	info, err := file.Stat()
	if err != nil || !info.Mode().IsRegular() || info.Size() != media.Size || !info.ModTime().Equal(media.ModTime) {
		_ = file.Close()
		return nil, nativeCompletedPlaybackMedia{}
	}
	return file, media
}

func (binding nativePlaybackCacheBinding) openHLSAsset(address, kind string) (nativeHLSPlaybackOpen, bool) {
	manager := binding.downloads
	if manager == nil {
		return nativeHLSPlaybackOpen{}, false
	}
	manager.mu.Lock()
	defer manager.mu.Unlock()
	record := manager.jobs[binding.id]
	playback := manager.currentHLSPlaybackLocked(record)
	if manager.moving || manager.loadErr != nil || record == nil || playback == nil ||
		!playback.hasIdentity(binding.identity) ||
		playback.URL != binding.identityURL ||
		record.Origin == nativePlaybackCacheOrigin && !record.cacheOwners[binding.owner] {
		return nativeHLSPlaybackOpen{}, false
	}
	marker, err := os.ReadFile(filepath.Join(manager.jobDirectory(record.nativeDownloadJob), ".bundle"))
	if err != nil || string(marker) != playback.Fingerprint {
		return nativeHLSPlaybackOpen{}, false
	}
	for _, asset := range playback.Assets {
		if asset.Address != address || asset.Size <= 0 || asset.Kind != "" && kind != "" && asset.Kind != kind {
			continue
		}
		name := asset.File
		if kind == "child_playlist" && asset.Original != "" {
			name = asset.Original
		}
		relative, err := filepath.Rel(manager.root, filepath.Join(manager.jobDirectory(record.nativeDownloadJob), name))
		if err != nil || !filepath.IsLocal(relative) {
			continue
		}
		root, err := os.OpenRoot(manager.root)
		if err != nil {
			continue
		}
		file, openErr := root.Open(relative)
		_ = root.Close()
		if openErr != nil {
			continue
		}
		opened := nativeHLSPlaybackOpen{file: file, name: name, size: asset.Size, kind: kind,
			media: nativeCompletedPlaybackMedia{Identity: record.HLSPlayback.Identity, Size: asset.Size, ModTime: asset.ModTime}}
		return opened, true
	}
	return nativeHLSPlaybackOpen{}, false
}

func (binding nativePlaybackCacheBinding) hlsAssetContent(address, kind string) ([]byte, int64, bool) {
	manager := binding.downloads
	if manager == nil {
		return nil, 0, false
	}
	manager.mu.Lock()
	defer manager.mu.Unlock()
	record := manager.jobs[binding.id]
	playback := manager.currentHLSPlaybackLocked(record)
	if manager.moving || manager.loadErr != nil || record == nil || playback == nil ||
		!playback.hasIdentity(binding.identity) ||
		playback.URL != binding.identityURL ||
		record.Origin == nativePlaybackCacheOrigin && !record.cacheOwners[binding.owner] {
		return nil, 0, false
	}
	marker, err := os.ReadFile(filepath.Join(manager.jobDirectory(record.nativeDownloadJob), ".bundle"))
	if err != nil || string(marker) != playback.Fingerprint {
		return nil, 0, false
	}
	for _, asset := range playback.Assets {
		if asset.Address != address || asset.Size <= 0 || asset.Kind != "" && kind != "" && asset.Kind != kind {
			continue
		}
		name := asset.File
		if kind == "child_playlist" && asset.Original != "" {
			name = asset.Original
		}
		relative, err := filepath.Rel(manager.root, filepath.Join(manager.jobDirectory(record.nativeDownloadJob), name))
		if err != nil || !filepath.IsLocal(relative) {
			continue
		}
		root, err := os.OpenRoot(manager.root)
		if err != nil {
			continue
		}
		content, readErr := readAllLimitRoot(root, relative, 4<<20+1)
		_ = root.Close()
		if readErr != nil || len(content) > 4<<20 {
			continue
		}
		return content, int64(len(content)), true
	}
	return nil, 0, false
}

func readAllLimitRoot(root *os.Root, name string, limit int64) ([]byte, error) {
	file, err := root.Open(name)
	if err != nil {
		return nil, err
	}
	defer file.Close()
	var data []byte
	buffer := make([]byte, 32<<10)
	for {
		count, readErr := file.Read(buffer)
		if count > 0 {
			data = append(data, buffer[:count]...)
			if int64(len(data)) > limit {
				return data, nil
			}
		}
		if readErr != nil {
			if readErr == io.EOF {
				return data, nil
			}
			return data, readErr
		}
	}
}

func (binding nativePlaybackCacheBinding) hlsStatus() (nativeHLSPlaybackRecord, bool) {
	manager := binding.downloads
	if manager == nil {
		return nativeHLSPlaybackRecord{}, false
	}
	manager.mu.Lock()
	defer manager.mu.Unlock()
	record := manager.jobs[binding.id]
	playback := manager.currentHLSPlaybackLocked(record)
	if manager.moving || manager.loadErr != nil || record == nil || playback == nil ||
		!playback.hasIdentity(binding.identity) ||
		playback.URL != binding.identityURL ||
		record.Origin == nativePlaybackCacheOrigin && !record.cacheOwners[binding.owner] {
		return nativeHLSPlaybackRecord{}, false
	}
	marker, err := os.ReadFile(filepath.Join(manager.jobDirectory(record.nativeDownloadJob), ".bundle"))
	if err != nil || string(marker) != playback.Fingerprint {
		return nativeHLSPlaybackRecord{}, false
	}
	return *playback, true
}

func (binding nativePlaybackCacheBinding) hlsAssetInfo(address, kind string) (nativeHLSPlaybackAsset, bool) {
	manager := binding.downloads
	if manager == nil {
		return nativeHLSPlaybackAsset{}, false
	}
	manager.mu.Lock()
	defer manager.mu.Unlock()
	record := manager.jobs[binding.id]
	playback := manager.currentHLSPlaybackLocked(record)
	if manager.moving || manager.loadErr != nil || record == nil || playback == nil ||
		!playback.hasIdentity(binding.identity) ||
		playback.URL != binding.identityURL ||
		record.Origin == nativePlaybackCacheOrigin && !record.cacheOwners[binding.owner] {
		return nativeHLSPlaybackAsset{}, false
	}
	marker, err := os.ReadFile(filepath.Join(manager.jobDirectory(record.nativeDownloadJob), ".bundle"))
	if err != nil || string(marker) != playback.Fingerprint {
		return nativeHLSPlaybackAsset{}, false
	}
	for _, asset := range playback.Assets {
		if asset.Address != address || asset.Size <= 0 {
			continue
		}
		if asset.Kind != "" && kind != "" && asset.Kind != kind {
			continue
		}
		info, err := os.Stat(filepath.Join(manager.jobDirectory(record.nativeDownloadJob), asset.File))
		if err != nil || !info.Mode().IsRegular() || info.Size() != asset.Size {
			continue
		}
		asset.Kind = kind
		asset.ModTime = info.ModTime()
		return asset, true
	}
	return nativeHLSPlaybackAsset{}, false
}

func (session *nativeStreamSession) markPlaybackVersionLocked(version nativePlaybackMediaVersion) {
	if !nativeStrongETag(version.etag) {
		version.etag = ""
	}
	if !session.mediaObserved {
		session.mediaObserved, session.mediaVersion = true, version
		return
	}
	old := session.mediaVersion
	if old.etag == "" || old.etag != version.etag || old.total > 0 && version.total > 0 && old.total != version.total {
		session.mediaVersion = nativePlaybackMediaVersion{}
	} else if old.total <= 0 {
		session.mediaVersion.total = version.total
	}
}

func (session *nativeStreamSession) observePlaybackVersion(version nativePlaybackMediaVersion) {
	session.mu.Lock()
	defer session.mu.Unlock()
	session.markPlaybackVersionLocked(version)
}

func (session *nativeStreamSession) observeRemotePlayback() func(*http.Response) {
	session.mu.Lock()
	session.mediaPending++
	session.mu.Unlock()
	return func(response *http.Response) {
		session.mu.Lock()
		defer session.mu.Unlock()
		session.mediaPending--
		if response != nil && (response.StatusCode == http.StatusOK || response.StatusCode == http.StatusPartialContent) {
			version := nativePlaybackMediaVersion{total: response.ContentLength}
			if nativeIdentityResponse(response) {
				version.etag = response.Header.Get("ETag")
			}
			if response.StatusCode == http.StatusPartialContent {
				_, _, version.total, _ = nativeContentRange(response.Header.Get("Content-Range"))
			}
			session.markPlaybackVersionLocked(version)
		}
	}
}

func (session *nativeStreamSession) observeHLSRemoteStart() func() {
	session.mu.Lock()
	session.hlsPending++
	session.mu.Unlock()
	return func() {
		session.mu.Lock()
		session.hlsPending--
		session.mu.Unlock()
	}
}

func (session *nativeStreamSession) observeHLSRemote(address string, body []byte) {
	digest := sha256.Sum256(body)
	session.mu.Lock()
	defer session.mu.Unlock()
	session.hlsMediaObserved = true
	session.hlsDecoded = false
	session.hlsAddress, session.hlsIdentity = address, hex.EncodeToString(digest[:])
	session.hlsTotal = int64(len(body))
}

func (session *nativeStreamSession) clearHLSRemoteLocked() {
	session.hlsMediaObserved = false
	session.hlsDecoded = false
	session.hlsAddress, session.hlsIdentity = "", ""
	session.hlsTotal = 0
}

func (session *nativeStreamSession) hlsLocalRejectedLocked(address string, identity string, size int64) bool {
	return session.hlsMediaObserved && session.hlsAddress == address &&
		(session.hlsIdentity != identity || session.hlsTotal != size)
}

func (session *nativeStreamSession) openHLSPlayback(serve bool, address, kind string) (nativeHLSPlaybackOpen, bool) {
	session.mu.Lock()
	binding := session.hlsPlayback
	ok := session.hlsPending == 0
	session.mu.Unlock()
	if !ok {
		return nativeHLSPlaybackOpen{}, false
	}
	opened, found := binding.openHLSAsset(address, kind)
	if !found {
		return nativeHLSPlaybackOpen{}, false
	}
	identity := opened.media.Identity
	playlist := opened.kind == "child_playlist"
	if playlist {
		content, err := readAllLimit(opened.file, 4<<20+1)
		_, _ = opened.file.Seek(0, 0)
		if err != nil || len(content) > 4<<20 {
			_ = opened.file.Close()
			return nativeHLSPlaybackOpen{}, false
		}
		digest := sha256.Sum256(content)
		identity = hex.EncodeToString(digest[:])
		opened.media.Identity = identity
		opened.media.Size = int64(len(content))
	}
	session.mu.Lock()
	defer session.mu.Unlock()
	if session.hlsPlayback != binding || session.ctx.Err() != nil || session.hlsPending > 0 {
		_ = opened.file.Close()
		return nativeHLSPlaybackOpen{}, false
	}
	decoded := kind == decodedSegmentKind
	if session.hlsDecoded == decoded && session.hlsLocalRejectedLocked(address, identity, opened.media.Size) {
		_ = opened.file.Close()
		return nativeHLSPlaybackOpen{}, false
	}
	if serve {
		session.hlsMediaObserved, session.hlsAddress, session.hlsIdentity = true, address, identity
		session.hlsDecoded = decoded
		session.hlsTotal = opened.media.Size
		if playlist {
			session.markPlaybackVersionLocked(nativePlaybackMediaVersion{identity, opened.media.Size})
		}
	}
	return opened, true
}

func readAllLimit(file *os.File, limit int64) ([]byte, error) {
	var data []byte
	buffer := make([]byte, 32<<10)
	for {
		count, err := file.Read(buffer)
		if count > 0 {
			data = append(data, buffer[:count]...)
			if int64(len(data)) > limit {
				return data, nil
			}
		}
		if err != nil {
			if err == io.EOF {
				return data, nil
			}
			return data, err
		}
	}
}

func (session *nativeStreamSession) openCompletedPlayback(serve bool) (*os.File, nativeCompletedPlaybackMedia) {
	session.mu.Lock()
	binding := session.playbackCache
	session.mu.Unlock()
	file, media := binding.openCompleted()
	if file == nil {
		return nil, media
	}
	session.mu.Lock()
	defer session.mu.Unlock()
	version := session.mediaVersion
	if session.playbackCache != binding || session.ctx.Err() != nil || session.mediaPending > 0 ||
		session.mediaObserved && (media.ETag == "" || version.etag != media.ETag || version.total > 0 && version.total != media.Size) {
		_ = file.Close()
		return nil, nativeCompletedPlaybackMedia{}
	}
	if media.ETag == "" && session.mediaLocal.Identity != "" && session.mediaLocal != media {
		_ = file.Close()
		return nil, nativeCompletedPlaybackMedia{}
	}
	if serve {
		if media.ETag != "" {
			session.markPlaybackVersionLocked(nativePlaybackMediaVersion{media.ETag, media.Size})
		}
		session.mediaLocal = media
	}
	return file, media
}
