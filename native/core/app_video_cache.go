package core

import (
	"container/list"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"
)

const (
	nativeVideoCacheDefault = 1 << 30
	nativeVideoCacheMax     = 16 << 30
	nativeVideoCacheFolder  = "video-ranges-v1"
	nativeVideoMaxFiles     = 32768
)

type nativeVideoCacheInfo struct {
	Bytes    int64 `json:"bytes"`
	Capacity int64 `json:"capacity"`
}

type nativeVideoExtent struct {
	asset, version, digest string
	start, size            int64
	used                   time.Time
}

func (part nativeVideoExtent) name() string {
	return part.asset + "." + part.version + "." + strconv.FormatInt(part.start, 10) + "." + part.digest
}

var nativeVideoFileName = regexp.MustCompile(`^([a-f0-9]{32})\.([a-f0-9]{32})\.(0|[1-9][0-9]{0,18})\.([a-f0-9]{32})$`)

type nativeVideoDiskCache struct {
	directory, settings string
	mu                  sync.Mutex
	capacity, size      int64
	generation          uint64
	assets              map[string]map[*list.Element]struct{}
	order               list.List
}

func nativeVideoCacheKey(parts ...any) string {
	body, _ := json.Marshal(parts)
	return nativeVideoDigest(body)
}

func nativeVideoDigest(data []byte) string {
	sum := sha256.Sum256(data)
	return hex.EncodeToString(sum[:16])
}

func nativeResolvedStoragePath(path string) string {
	var missing []string
	for filepath.IsAbs(path) {
		if resolved, err := filepath.EvalSymlinks(path); err == nil {
			return filepath.Join(append([]string{resolved}, missing...)...)
		} else if !errors.Is(err, fs.ErrNotExist) {
			break
		}
		parent := filepath.Dir(path)
		if parent == path {
			break
		}
		missing = append([]string{filepath.Base(path)}, missing...)
		path = parent
	}
	return ""
}

func (engine *nativeEngine) safeCacheRoot() (string, bool) {
	cache := nativeResolvedStoragePath(engine.cacheDirectory)
	data := nativeResolvedStoragePath(engine.directory)
	downloads := nativeResolvedStoragePath(engine.downloads.root)
	if cache == "" || filepath.Dir(cache) == cache || data == "" || downloads == "" ||
		nativePathInside(cache, data) || nativePathsOverlap(cache, downloads) {
		return "", false
	}
	return cache, true
}

func (engine *nativeEngine) initVideoDiskCache() {
	cache, safe := engine.safeCacheRoot()
	if !safe {
		return
	}
	disk := &nativeVideoDiskCache{
		directory: filepath.Join(cache, nativeVideoCacheFolder),
		settings:  filepath.Join(engine.directory, "video-cache-settings.json"),
		capacity:  nativeVideoCacheDefault,
	}
	if file, err := os.Open(disk.settings); err == nil {
		var stored *int64
		body, err := io.ReadAll(io.LimitReader(file, 64))
		_ = file.Close()
		if err == nil && len(body) < 64 && json.Unmarshal(body, &stored) == nil &&
			stored != nil && *stored >= 0 && *stored <= nativeVideoCacheMax {
			disk.capacity = *stored
		}
	}
	engine.videoDisk = disk
}

func (cache *nativeVideoDiskCache) safeDirectory() bool {
	info, err := os.Lstat(cache.directory)
	return os.IsNotExist(err) || err == nil && info.IsDir()
}

func (cache *nativeVideoDiskCache) loadLocked() {
	if cache.assets != nil {
		return
	}
	cache.assets = make(map[string]map[*list.Element]struct{})
	if !cache.safeDirectory() {
		return
	}
	entries, _ := os.ReadDir(cache.directory)
	var parts []nativeVideoExtent
	for _, entry := range entries {
		if !entry.Type().IsRegular() {
			continue
		}
		if strings.HasPrefix(entry.Name(), ".cache-write-") {
			_ = os.Remove(filepath.Join(cache.directory, entry.Name()))
			continue
		}
		fields := nativeVideoFileName.FindStringSubmatch(entry.Name())
		if fields == nil {
			continue
		}
		start, err := strconv.ParseInt(fields[3], 10, 64)
		info, statErr := entry.Info()
		if statErr != nil {
			continue
		}
		if err != nil || info.Size() <= 0 || info.Size() > nativeSharedBlockSize || start+info.Size() < start {
			_ = os.Remove(filepath.Join(cache.directory, entry.Name()))
			continue
		}
		parts = append(parts, nativeVideoExtent{fields[1], fields[2], fields[4], start, info.Size(), info.ModTime()})
	}
	sort.Slice(parts, func(i, j int) bool { return parts[i].used.Before(parts[j].used) })
	for _, part := range parts {
		cache.addLocked(part)
	}
	cache.trimLocked(cache.capacity, nativeVideoMaxFiles)
}

func (cache *nativeVideoDiskCache) addLocked(part nativeVideoExtent) {
	if cache.assets[part.asset] == nil {
		cache.assets[part.asset] = make(map[*list.Element]struct{})
	}
	cache.assets[part.asset][cache.order.PushBack(part)] = struct{}{}
	cache.size += part.size
}

func (cache *nativeVideoDiskCache) removeLocked(element *list.Element) {
	part := element.Value.(nativeVideoExtent)
	if err := os.Remove(filepath.Join(cache.directory, part.name())); err == nil || os.IsNotExist(err) {
		cache.size -= part.size
		cache.order.Remove(element)
		delete(cache.assets[part.asset], element)
		if len(cache.assets[part.asset]) == 0 {
			delete(cache.assets, part.asset)
		}
	}
}

func (cache *nativeVideoDiskCache) trimLocked(target int64, maxFiles int) {
	for entry := cache.order.Front(); (cache.size > target || cache.order.Len() > maxFiles) && entry != nil; {
		next := entry.Next()
		cache.removeLocked(entry)
		entry = next
	}
}

func (cache *nativeVideoDiskCache) info() nativeVideoCacheInfo {
	if cache == nil {
		return nativeVideoCacheInfo{}
	}
	cache.mu.Lock()
	defer cache.mu.Unlock()
	cache.assets = nil
	cache.order.Init()
	cache.size = 0
	cache.loadLocked()
	return nativeVideoCacheInfo{cache.size, cache.capacity}
}

func (cache *nativeVideoDiskCache) setCapacity(capacity int64) error {
	if cache == nil || capacity < 0 || capacity > nativeVideoCacheMax {
		return errors.New("视频缓存容量无效")
	}
	cache.mu.Lock()
	defer cache.mu.Unlock()
	if err := nativeDownloadWrite(cache.settings, []byte(strconv.FormatInt(capacity, 10))); err != nil {
		return errors.New("无法保存视频缓存容量")
	}
	if capacity == 0 {
		cache.generation++
	}
	cache.capacity = capacity
	cache.loadLocked()
	if cache.safeDirectory() {
		cache.trimLocked(capacity, nativeVideoMaxFiles)
	}
	if cache.size > capacity {
		return errors.New("部分缓存正在使用，未能全部清理")
	}
	return nil
}

func (cache *nativeVideoDiskCache) start(asset string) (generation uint64, enabled, present bool) {
	cache.mu.Lock()
	defer cache.mu.Unlock()
	cache.loadLocked()
	return cache.generation, cache.capacity > 0, len(cache.assets[asset]) > 0
}

func (cache *nativeVideoDiskCache) ranges(asset, version string) []nativeCachedBytes {
	cache.mu.Lock()
	defer cache.mu.Unlock()
	var ranges []nativeCachedBytes
	for element := range cache.assets[asset] {
		part := element.Value.(nativeVideoExtent)
		if part.version == version {
			ranges = append(ranges, nativeCachedBytes{part.start, part.start + part.size})
		}
	}
	return ranges
}

func (cache *nativeVideoDiskCache) covers(asset, version string, start, end int64) bool {
	parts := cache.ranges(asset, version)
	sort.Slice(parts, func(i, j int) bool { return parts[i].Start < parts[j].Start })
	for _, part := range parts {
		if part.Start > start {
			break
		}
		start = max(start, part.EndExclusive)
	}
	return start >= end
}

func (cache *nativeVideoDiskCache) read(asset, version string, offset, end int64) ([]byte, int64) {
	cache.mu.Lock()
	defer cache.mu.Unlock()
	if cache.capacity == 0 || len(cache.assets[asset]) == 0 || !cache.safeDirectory() {
		return nil, end
	}
	var best *list.Element
	next, covered := end, offset
	for element := range cache.assets[asset] {
		part := element.Value.(nativeVideoExtent)
		if part.version != version {
			continue
		}
		if part.start > offset {
			next = min(next, part.start)
		} else if part.start+part.size > covered {
			best, covered = element, part.start+part.size
		}
	}
	if best != nil {
		part := best.Value.(nativeVideoExtent)
		path := filepath.Join(cache.directory, part.name())
		if info, err := os.Lstat(path); err == nil && info.Mode().IsRegular() && info.Size() == part.size {
			if data, err := os.ReadFile(path); err == nil && int64(len(data)) == part.size && nativeVideoDigest(data) == part.digest {
				cache.order.MoveToBack(best)
				now := time.Now()
				_ = os.Chtimes(path, now, now)
				return data[offset-part.start : min(part.size, end-part.start)], next
			}
		}
		cache.removeLocked(best)
	}
	return nil, next
}

func (cache *nativeVideoDiskCache) write(generation uint64, asset, version string, start int64, body []byte) {
	size := int64(len(body))
	if size <= 0 || size > nativeSharedBlockSize {
		return
	}
	part := nativeVideoExtent{asset, version, nativeVideoDigest(body), start, size, time.Now()}
	cache.mu.Lock()
	defer cache.mu.Unlock()
	if generation != cache.generation || size > cache.capacity || !cache.safeDirectory() {
		return
	}
	cache.loadLocked()
	for element := range cache.assets[asset] {
		previous := element.Value.(nativeVideoExtent)
		if previous.version == version && previous.start == start {
			if previous.size >= size {
				return
			}
			cache.removeLocked(element)
		}
	}
	cache.trimLocked(cache.capacity-size, nativeVideoMaxFiles-1)
	if cache.size+size <= cache.capacity && cache.order.Len() < nativeVideoMaxFiles &&
		writeNativeCacheFile(filepath.Join(cache.directory, part.name()), body) == nil {
		cache.addLocked(part)
	}
}

func (cache *nativeVideoDiskCache) clear(clear func() []string) []string {
	if cache == nil {
		return clear()
	}
	cache.mu.Lock()
	defer cache.mu.Unlock()
	cache.generation++
	leftover := clear()
	cache.assets = nil
	cache.order.Init()
	cache.size = 0
	return leftover
}
