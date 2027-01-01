package core

import (
	"os"
	"path/filepath"
	"testing"
)

func TestStatePathSanitizesWindowsReservedCharacters(t *testing.T) {
	if safe := safeStateFileName("device:aitingduanju"); safe != "device%3Aaitingduanju" {
		t.Fatalf("unexpected safe name %q", safe)
	}
	if safe := safeStateFileName("a/b\\c"); safe != "a%2Fb%5Cc" {
		t.Fatalf("unexpected safe name %q", safe)
	}
	if safe := safeStateFileName("token"); safe != "token" {
		t.Fatalf("plain name changed to %q", safe)
	}
}

func TestDownloaderSaveStateRoundTripsColonKey(t *testing.T) {
	directory := t.TempDir()
	downloader := &Downloader{cfg: Config{dataDir: directory}}
	if err := downloader.SaveState("module-aitingduanju-device:aitingduanju", []byte("id")); err != nil {
		t.Fatalf("SaveState: %v", err)
	}
	data, err := downloader.LoadState("module-aitingduanju-device:aitingduanju")
	if err != nil {
		t.Fatalf("LoadState: %v", err)
	}
	if string(data) != "id" {
		t.Fatalf("unexpected state %q", data)
	}
	entries, _ := os.ReadDir(directory)
	if len(entries) != 1 || filepath.Base(entries[0].Name()) != "module-aitingduanju-device%3Aaitingduanju" {
		t.Fatalf("unexpected files: %v", entries)
	}
}
