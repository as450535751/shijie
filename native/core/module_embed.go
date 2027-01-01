//go:build shijie_bundle

package core

import (
	"embed"
	"io/fs"
)

//go:embed bundled/*/manifest.json bundled/*/main.js
var embeddedModules embed.FS

func init() {
	modules, err := fs.Sub(embeddedModules, "bundled")
	if err != nil {
		panic(err)
	}
	bundledModules = modules
}
