package core

import (
	"context"
	"image"
	"image/jpeg"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestCoverThumbnailPreservesAspectAndOriginal(t *testing.T) {
	directory := t.TempDir()
	cache := newNativeCoverCache(directory, &Downloader{})
	if err := os.MkdirAll(cache.directory, 0700); err != nil {
		t.Fatal(err)
	}
	key := strings.Repeat("1", 64)
	path := filepath.Join(cache.directory, key+".img")
	file, err := os.Create(path)
	if err != nil {
		t.Fatal(err)
	}
	if err := jpeg.Encode(file, image.NewRGBA(image.Rect(0, 0, 800, 1200)), nil); err != nil {
		t.Fatal(err)
	}
	if err := file.Close(); err != nil {
		t.Fatal(err)
	}
	info, err := os.Stat(path)
	if err != nil {
		t.Fatal(err)
	}
	cache.entries[key] = nativeCoverEntry{size: info.Size()}
	cache.size = info.Size()
	target := cache.thumbnail(context.Background(), path)
	if target == path {
		t.Fatal("thumbnail not generated")
	}
	for name, want := range map[string]image.Point{target: {X: 320, Y: 480}, path: {X: 800, Y: 1200}} {
		file, err := os.Open(name)
		if err != nil {
			t.Fatal(err)
		}
		config, err := jpeg.DecodeConfig(file)
		_ = file.Close()
		if err != nil || (image.Pt(config.Width, config.Height) != want) {
			t.Fatalf("%s = %v, %v", name, config, err)
		}
	}
	if cache.entries[key].thumbSize == 0 || cache.size <= info.Size() {
		t.Fatal("thumbnail storage unaccounted")
	}
}
