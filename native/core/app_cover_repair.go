package core

import (
	"context"
	"errors"
	"io"
	"os"
	"slices"
	"strings"
	"time"
)

type nativeCoverNetworkKey struct{}

type nativeCoverRepairKey struct {
	dramaID string
	cover   string
}

type nativeCoverRepair struct {
	done    chan struct{}
	address string
	err     error
	retryAt time.Time
}

func (cache *nativeCoverCache) load(ctx context.Context, drama LibraryDrama, force bool) (string, string, error) {
	key := nativeCoverRepairKey{dramaID: drama.ID, cover: drama.Cover}
	cache.mu.Lock()
	if repair := cache.repairs[key]; repair != nil && repair.err == nil && repair.address != "" {
		drama.Cover = repair.address
	}
	cache.mu.Unlock()
	path, err := cache.loadAddress(ctx, drama, force)
	if err == nil || ctx.Err() != nil {
		return path, drama.Cover, err
	}
	address, repairErr := cache.repair(ctx, key, drama, force)
	if repairErr != nil || address == "" || address == drama.Cover {
		return "", "", err
	}
	drama.Cover = address
	path, err = cache.loadAddress(ctx, drama, force)
	return path, address, err
}

func (cache *nativeCoverCache) repair(ctx context.Context, key nativeCoverRepairKey, drama LibraryDrama, force bool) (string, error) {
	cache.mu.Lock()
	if previous := cache.repairs[key]; previous != nil {
		if previous.retryAt.IsZero() {
			cache.mu.Unlock()
			select {
			case <-ctx.Done():
				return "", ctx.Err()
			case <-previous.done:
				return previous.address, previous.err
			}
		}
		if !force && time.Now().Before(previous.retryAt) {
			cache.mu.Unlock()
			return previous.address, previous.err
		}
	}
	if len(cache.repairs) >= 512 {
		for key, entry := range cache.repairs {
			if !entry.retryAt.IsZero() {
				delete(cache.repairs, key)
				break
			}
		}
		if len(cache.repairs) >= 512 {
			cache.mu.Unlock()
			return "", errors.New("海报正在加载，请稍后重试")
		}
	}
	call := &nativeCoverRepair{done: make(chan struct{})}
	cache.repairs[key] = call
	cache.mu.Unlock()
	work, cancel := context.WithTimeout(ctx, 15*time.Second)
	defer cancel()
	var address string
	var err error
	select {
	case cache.repairSlots <- struct{}{}:
		address, err = cache.downloader.nativeCoverAddress(work, drama)
		address = preserveNativeCoverHeaders(drama.Cover, NormalizeNativeCoverAddress(address))
		<-cache.repairSlots
	case <-work.Done():
		err = work.Err()
	}
	cache.mu.Lock()
	call.address, call.err, call.retryAt = address, err, time.Now().Add(5*time.Minute)
	close(call.done)
	cache.mu.Unlock()
	return address, err
}

func (engine *nativeEngine) loadCover(ctx context.Context, drama LibraryDrama, force, thumbnail bool) (map[string]any, error) {
	if drama.Cover == "" {
		engine.mu.Lock()
		if cached, found := engine.lookupDramaLocked(drama.Source, drama.ID); found && cached.Cover != "" {
			drama.Cover = cached.Cover
		}
		engine.mu.Unlock()
	}
	path, address, err := engine.covers.load(ctx, drama, force)
	if err != nil {
		return nil, err
	}
	if address != "" && address != drama.Cover {
		engine.saveCoverAddress(drama, address)
	}
	original := path
	if thumbnail {
		path = engine.covers.thumbnail(ctx, original)
	}
	file, err := os.Open(path)
	if err != nil && path != original {
		path = original
		file, err = os.Open(original)
	}
	if err != nil {
		return nil, err
	}
	defer file.Close()
	header := make([]byte, 256)
	count, err := file.Read(header)
	if err != nil && err != io.EOF {
		return nil, err
	}
	return map[string]any{"path": path, "heic": isHEICImage(header[:count])}, nil
}

func (engine *nativeEngine) saveCoverAddress(drama LibraryDrama, address string) {
	engine.mu.Lock()
	defer engine.mu.Unlock()
	changed := false
	for key, items := range engine.catalogs {
		var updated []LibraryDrama
		for index := range items {
			if items[index].ID == drama.ID && items[index].Cover == drama.Cover {
				if updated == nil {
					updated = slices.Clone(items)
				}
				updated[index].Cover = address
			}
		}
		if updated != nil {
			engine.catalogs[key] = updated
			changed = true
		}
	}
	if changed {
		engine.writeCatalogDiskLocked()
	}
}

func (engine *nativeEngine) prepareCover(ctx context.Context, drama LibraryDrama) (any, error) {
	result, err := engine.loadCover(ctx, drama, false, false)
	if err != nil {
		return nil, err
	}
	if result["heic"] != true {
		return result, nil
	}
	file, err := os.Open(result["path"].(string))
	if err != nil {
		return nil, err
	}
	data, err := io.ReadAll(io.LimitReader(file, nativeCoverMaxBytes+1))
	file.Close()
	if err != nil {
		return nil, err
	}
	image, err := extractHEICImage(data)
	if err != nil {
		return nil, err
	}
	output, err := os.CreateTemp(engine.covers.directory, ".decode-*.hevc")
	if err != nil {
		return nil, err
	}
	_, writeErr := output.Write(image.data)
	closeErr := output.Close()
	if writeErr != nil || closeErr != nil {
		os.Remove(output.Name())
		return nil, errors.Join(writeErr, closeErr)
	}
	result["input"], result["filters"] = output.Name(), strings.Join(image.filters, ",")
	return result, nil
}
