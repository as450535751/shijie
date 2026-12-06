package core

import (
	"path/filepath"
	"testing"
)

func TestModuleEditorKeepsAndRestoresLastWorkingVersion(t *testing.T) {
	cfg := DefaultConfig()
	cfg.dataDir = t.TempDir()
	engine := &nativeEngine{downloader: &Downloader{cfg: cfg}}
	const id = "editorrollbackfixture"
	t.Cleanup(func() {
		loadedModules.Lock()
		defer loadedModules.Unlock()
		Unregister(id)
		delete(loadedModules.ids, id)
	})
	const manifest = `{"id":"editorrollbackfixture","name":"Test","runtime":"js","api":1,"adult":false}`
	const initial = `module.exports = { categories() { return []; } };`
	const edited = `module.exports = { categories() { return [{id: "edited"}]; } };`
	if _, err := engine.moduleWrite(id, initial, manifest); err != nil {
		t.Fatal(err)
	}
	if _, err := engine.moduleWrite(id, edited, manifest); err != nil {
		t.Fatal(err)
	}
	if _, err := engine.moduleWrite(id, `throw new Error("broken at startup");`, manifest); err == nil {
		t.Fatal("invalid initialization accepted")
	}
	result, err := engine.moduleRead(id)
	if err != nil || result["code"] != edited || result["hasPrevious"] != true {
		t.Fatalf("active module = %v, %v", result, err)
	}
	if _, err := engine.moduleRestore(id); err != nil {
		t.Fatal(err)
	}
	result, err = engine.moduleRead(id)
	if err != nil || result["code"] != initial {
		t.Fatalf("restored module at %s = %v, %v", filepath.Join(cfg.dataDir, id), result, err)
	}
}
