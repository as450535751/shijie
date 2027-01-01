package core

import (
	"archive/zip"
	"bytes"
	"context"
	"crypto/rand"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"path"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
	"time"

	"duanjuapp/native/core/internal/mirror"
)

const (
	modulePackageBytes  = 8 << 20
	moduleManifestBytes = 64 << 10
	modulePackageFolder = "module-packages"
)

var modulePackageToken = regexp.MustCompile(`^[0-9a-f]{32}$`)

type nativeModuleDynamicHosts struct {
	Mode              string   `json:"mode"`
	Sources           []string `json:"sources,omitempty"`
	Max               int      `json:"max"`
	HTTPSOnly         bool     `json:"httpsOnly"`
	IncludeSubdomains bool     `json:"includeSubdomains,omitempty"`
	Active            []string `json:"active,omitempty"`
}

type nativeModuleInfo struct {
	ID               string                    `json:"id"`
	Name             string                    `json:"name"`
	Version          string                    `json:"version"`
	Description      string                    `json:"description"`
	API              int                       `json:"api,omitempty"`
	Hosts            []string                  `json:"hosts"`
	DynamicHosts     *nativeModuleDynamicHosts `json:"dynamicHosts,omitempty"`
	AutoSiteRecovery *nativeSiteRecovery       `json:"autoSiteRecovery,omitempty"`
	Capabilities     []string                  `json:"capabilities"`
	BaseURL          string                    `json:"baseUrl,omitempty"`
	Adult            bool                      `json:"adult"`
	Installed        bool                      `json:"installed"`
	Previous         string                    `json:"previous,omitempty"`
	Token            string                    `json:"token,omitempty"`
	Error            string                    `json:"error,omitempty"`
}

func moduleInfo(manifest ModuleManifest) nativeModuleInfo {
	var dynamic *nativeModuleDynamicHosts
	if cfg := manifest.DynamicHosts; cfg != nil {
		dynamic = &nativeModuleDynamicHosts{
			Mode:              cfg.Mode,
			Sources:           cfg.Sources,
			Max:               cfg.effectiveMax(),
			HTTPSOnly:         cfg.httpsOnly(),
			IncludeSubdomains: cfg.IncludeSubdomains,
		}
	}
	return nativeModuleInfo{
		ID:           manifest.ID,
		Name:         manifest.Name,
		Version:      manifest.Version,
		Description:  manifest.Description,
		API:          manifest.API,
		Hosts:        manifest.Hosts,
		DynamicHosts: dynamic,
		Capabilities: manifest.Capabilities,
		BaseURL:      manifest.BaseURL,
		Adult:        *manifest.Adult,
	}
}

func (engine *nativeEngine) activeModuleDynamicHosts(module *jsModule) []string {
	if module == nil || module.manifest.DynamicHosts == nil {
		return nil
	}
	if p, ok := engine.downloader.provider(module.manifest.ID); ok {
		if active, ok := p.(*jsProvider); ok {
			return active.module.dynamicHostsSnapshot()
		}
	}
	return engine.downloader.readStoredDynamicHosts(module)
}

func (engine *nativeEngine) modules() ([]nativeModuleInfo, error) {
	entries, err := os.ReadDir(engine.downloader.moduleRoot())
	if errors.Is(err, os.ErrNotExist) {
		return []nativeModuleInfo{}, nil
	}
	if err != nil {
		return nil, err
	}
	items := []nativeModuleInfo{}
	for _, entry := range entries {
		if !entry.IsDir() || strings.HasPrefix(entry.Name(), ".") {
			continue
		}
		module, err := readModule(filepath.Join(engine.downloader.moduleRoot(), entry.Name()))
		if err != nil {
			items = append(items, nativeModuleInfo{ID: entry.Name(), Name: entry.Name(), Error: err.Error()})
			continue
		}
		info := moduleInfo(module.manifest)
		info.AutoSiteRecovery = module.sitePolicy()
		if info.AutoSiteRecovery != nil {
			if provider, ok := engine.downloader.provider(module.manifest.ID); ok {
				if p, ok := provider.(*jsProvider); ok && p.module.revision == module.revision {
					info.AutoSiteRecovery = p.sitePolicy()
				}
			}
		}
		if info.DynamicHosts != nil {
			info.DynamicHosts.Active = engine.activeModuleDynamicHosts(module)
		}
		if !registeredProviderSource(module.manifest.ID) {
			info.Error = "模块未能加载，详见诊断日志"
		}
		items = append(items, info)
	}
	return items, nil
}

func (engine *nativeEngine) prepareModule(ctx context.Context, file, address, indexed string, bundled bool, mirrorURL ...string) (map[string]any, error) {
	var raw []byte
	var err error
	switch {
	case indexed != "":
		raw, err = engine.indexedModulePackage(ctx, indexed, bundled, mirrorURL...)
	case address != "":
		raw, err = engine.downloadModulePackage(ctx, address)
	default:
		raw, err = readModulePackage(file)
	}
	if err != nil {
		return nil, err
	}
	packages, err := modulePackageFiles(raw)
	if err != nil {
		return nil, err
	}
	folder := filepath.Join(engine.cacheDirectory, modulePackageFolder)
	if err := os.MkdirAll(folder, 0o700); err != nil {
		return nil, err
	}
	pruneModulePackages(folder, time.Now().Add(-24*time.Hour))
	infos := make([]nativeModuleInfo, 0, len(packages))
	staged := make([]string, 0, len(packages))
	prepared := false
	defer func() {
		if !prepared {
			for _, file := range staged {
				_ = os.Remove(file)
			}
		}
	}()
	for _, pack := range packages {
		module, err := parseModule(pack.manifest, pack.code)
		if err != nil {
			return nil, err
		}
		if indexed != "" && module.manifest.ID != indexed {
			return nil, fmt.Errorf("索引里的 %s 实际是模块 %s", indexed, module.manifest.ID)
		}
		if err := moduleConflict(module.manifest); err != nil {
			return nil, err
		}
		token := make([]byte, 16)
		if _, err := rand.Read(token); err != nil {
			return nil, err
		}
		info := moduleInfo(module.manifest)
		info.AutoSiteRecovery = module.sitePolicy()
		info.Token = hex.EncodeToString(token)
		target := filepath.Join(folder, info.Token+".zip")
		staged = append(staged, target)
		if err := writeModuleZip(target, pack.manifest, pack.code); err != nil {
			return nil, err
		}
		if installed, err := readModule(filepath.Join(engine.downloader.moduleRoot(), module.manifest.ID)); err == nil {
			info.Installed, info.Previous = true, installed.manifest.Version
		}
		infos = append(infos, info)
	}
	prepared = true
	return map[string]any{"modules": infos}, nil
}

func pruneModulePackages(folder string, before time.Time) {
	entries, err := os.ReadDir(folder)
	if err != nil {
		return
	}
	for _, entry := range entries {
		token, ok := strings.CutSuffix(entry.Name(), ".zip")
		if !ok || !modulePackageToken.MatchString(token) || !entry.Type().IsRegular() {
			continue
		}
		if info, err := entry.Info(); err == nil && info.ModTime().Before(before) {
			_ = os.Remove(filepath.Join(folder, entry.Name()))
		}
	}
}

func writeModuleZip(target string, manifest, code []byte) error {
	file, err := os.Create(target)
	if err != nil {
		return err
	}
	defer file.Close()
	writer := zip.NewWriter(file)
	for _, entry := range []struct {
		name string
		data []byte
	}{
		{moduleManifest, manifest},
		{moduleEntry, code},
	} {
		part, err := writer.Create(entry.name)
		if err != nil {
			writer.Close()
			return err
		}
		if _, err := part.Write(entry.data); err != nil {
			writer.Close()
			return err
		}
	}
	return writer.Close()
}

func (engine *nativeEngine) installModule(token string) (map[string]any, error) {
	if !modulePackageToken.MatchString(token) {
		return nil, errors.New("安装包已失效，请重新选择")
	}
	loadedModules.Lock()
	defer loadedModules.Unlock()
	staged := filepath.Join(engine.cacheDirectory, modulePackageFolder, token+".zip")
	raw, err := os.ReadFile(staged)
	if err != nil {
		return nil, errors.New("安装包已失效，请重新选择")
	}
	packages, err := modulePackageFiles(raw)
	if err != nil {
		return nil, err
	}
	if len(packages) != 1 {
		return nil, errors.New("安装包已失效，请重新选择")
	}
	module, err := parseModule(packages[0].manifest, packages[0].code)
	if err != nil {
		return nil, err
	}
	d := engine.downloader
	if err := moduleConflict(module.manifest); err != nil {
		return nil, err
	}
	id := module.manifest.ID
	if err := d.writeModuleLocked(id, packages[0].manifest, packages[0].code); err != nil {
		return nil, err
	}
	if err := d.markBundledRemoved(id, false); err != nil {
		return nil, err
	}
	_ = os.Remove(staged)
	d.replaceModuleLocked(module)
	if !registeredProviderSource(id) {
		return nil, errors.New("模块已写入但未能加载，详见诊断日志")
	}
	return map[string]any{"source": id, "sources": engine.sourceList()}, nil
}

func (engine *nativeEngine) uninstallModule(name string) (map[string]any, error) {
	if name == "" || !filepath.IsLocal(name) || filepath.Base(name) != name || strings.HasPrefix(name, ".") {
		return nil, errors.New("模块标识无效")
	}
	d := engine.downloader
	loadedModules.Lock()
	defer loadedModules.Unlock()
	if moduleIDPattern.MatchString(name) {
		if err := d.removeSiteAccess(name); err != nil {
			return nil, err
		}
	}
	if err := os.RemoveAll(d.previousModule(name)); err != nil {
		return nil, err
	}
	if err := os.RemoveAll(filepath.Join(d.moduleRoot(), name)); err != nil {
		return nil, err
	}
	d.removeModuleDynamicHosts(name)
	if err := d.markBundledRemoved(name, true); err != nil {
		return nil, err
	}
	d.reloadModuleLocked(name)
	if err := engine.forgetModuleCachesLocked(name); err != nil {
		return nil, err
	}
	return map[string]any{"sources": engine.sourceList()}, nil
}

func (engine *nativeEngine) moduleRead(name string) (map[string]any, error) {
	if !moduleIDPattern.MatchString(name) {
		return nil, errors.New("模块标识无效")
	}
	loadedModules.Lock()
	defer loadedModules.Unlock()
	root := filepath.Join(engine.downloader.moduleRoot(), name)
	_, previousErr := os.Stat(engine.downloader.previousModule(name))
	manifest, err := os.ReadFile(filepath.Join(root, moduleManifest))
	if err != nil {
		return nil, errors.New("模块文件不存在，可能已被卸载")
	}
	code, err := os.ReadFile(filepath.Join(root, moduleEntry))
	if err != nil {
		return nil, errors.New("模块脚本不存在，可能已被卸载")
	}
	return map[string]any{
		"source":      name,
		"manifest":    string(manifest),
		"code":        string(code),
		"hasPrevious": previousErr == nil,
	}, nil
}

func (engine *nativeEngine) moduleWrite(name, code, manifest string) (map[string]any, error) {
	if !moduleIDPattern.MatchString(name) {
		return nil, errors.New("模块标识无效")
	}
	rawManifest := []byte(manifest)
	if len(rawManifest) > moduleManifestBytes {
		return nil, errors.New("清单文件过大")
	}
	if len(code) > moduleEntryBytes {
		return nil, errors.New("脚本文件过大")
	}
	module, err := parseModule(rawManifest, []byte(code))
	if err != nil {
		return nil, err
	}
	if module.manifest.ID != name {
		return nil, errors.New("清单里的标识与该模块不一致，请保持不变")
	}
	return engine.activateEditedModule(module, rawManifest, []byte(code))
}

func (engine *nativeEngine) moduleRestore(id string) (map[string]any, error) {
	if !moduleIDPattern.MatchString(id) {
		return nil, errors.New("模块标识无效")
	}
	loadedModules.Lock()
	defer loadedModules.Unlock()
	path := engine.downloader.previousModule(id)
	manifest, err := os.ReadFile(filepath.Join(path, moduleManifest))
	if err != nil {
		return nil, errors.New("没有可恢复的模块版本")
	}
	code, err := os.ReadFile(filepath.Join(path, moduleEntry))
	if err != nil {
		return nil, err
	}
	module, err := parseModule(manifest, code)
	if err != nil {
		return nil, err
	}
	if module.manifest.ID != id {
		return nil, errors.New("备份模块标识不一致")
	}
	return engine.activateEditedModuleLocked(module, manifest, code)
}

func (engine *nativeEngine) activateEditedModule(module *jsModule, manifest, code []byte) (map[string]any, error) {
	loadedModules.Lock()
	defer loadedModules.Unlock()
	return engine.activateEditedModuleLocked(module, manifest, code)
}

// Module initialization may use persistent host state. Validate it against
// an isolated write buffer, keeping the installed module's state untouched.
type moduleValidationHost struct {
	Host
	state map[string][]byte
}

func (host *moduleValidationHost) SaveState(name string, value []byte) error {
	host.state[name] = value
	return nil
}

func (host *moduleValidationHost) LoadState(name string) ([]byte, error) {
	if value, ok := host.state[name]; ok {
		return value, nil
	}
	return host.Host.LoadState(name)
}

func (host *moduleValidationHost) RememberSite(source, site string) {}

func (engine *nativeEngine) activateEditedModuleLocked(module *jsModule, manifest, code []byte) (map[string]any, error) {
	d := engine.downloader
	id := module.manifest.ID
	if err := moduleConflict(module.manifest); err != nil {
		return nil, err
	}
	ctx, cancel := context.WithTimeout(context.Background(), moduleQuickTimeout)
	defer cancel()
	previousActive := module.active.Load()
	provider := module.provider(&moduleValidationHost{Host: d, state: map[string][]byte{}}).(*jsProvider)
	if _, err := provider.newInstance(ctx); err != nil {
		module.active.Store(previousActive)
		return nil, fmt.Errorf("模块初始化失败：%w", PublicError(err))
	}
	module.active.Store(nil)
	if err := d.writeModuleLocked(id, manifest, code); err != nil {
		module.active.Store(previousActive)
		return nil, err
	}
	d.replaceModuleLocked(module)
	return map[string]any{"source": id, "sources": engine.sourceList()}, nil
}

func (d *Downloader) previousModule(id string) string {
	return filepath.Join(d.moduleRoot(), "."+id+".previous")
}

func (d *Downloader) writeModuleLocked(id string, manifest, code []byte) error {
	root := d.moduleRoot()
	if err := os.MkdirAll(root, 0o700); err != nil {
		return err
	}
	temporary, err := os.MkdirTemp(root, "."+id+".installing-")
	if err != nil {
		return err
	}
	defer os.RemoveAll(temporary)
	if err := os.WriteFile(filepath.Join(temporary, moduleManifest), manifest, 0o600); err != nil {
		return err
	}
	if err := os.WriteFile(filepath.Join(temporary, moduleEntry), code, 0o600); err != nil {
		return err
	}
	target, previous := filepath.Join(root, id), d.previousModule(id)
	_, findErr := os.Stat(target)
	exists := findErr == nil
	if !exists && !errors.Is(findErr, os.ErrNotExist) {
		return findErr
	}
	active := d.activeSiteProvider(id)
	if active != nil {
		active.recovery.mu.Lock()
		defer active.recovery.mu.Unlock()
	}
	if exists {
		if err := os.RemoveAll(previous); err != nil {
			return err
		}
		if err := os.Rename(target, previous); err != nil {
			return err
		}
	}
	err = os.Rename(temporary, target)
	if err == nil {
		err = d.prepareSiteReplacement(id, manifest, code, exists)
		if err != nil {
			err = errors.Join(err, os.Rename(target, temporary))
		}
	}
	if err != nil && exists {
		return errors.Join(err, os.Rename(previous, target))
	}
	if err == nil && active != nil {
		active.retireSiteLocked()
	}
	return err
}

func (engine *nativeEngine) downloadModulePackage(ctx context.Context, address string) ([]byte, error) {
	parsed, err := url.Parse(strings.TrimSpace(address))
	if err != nil || (parsed.Scheme != "https" && parsed.Scheme != "http") || parsed.Host == "" {
		return nil, errors.New("请填写以 http:// 或 https:// 开头的安装包地址")
	}
	raw, err := engine.fetchLimited(ctx, parsed.String(), modulePackageBytes)
	if err != nil {
		return nil, fmt.Errorf("下载安装包失败：%w", err)
	}
	return raw, nil
}

func (engine *nativeEngine) fetchLimited(ctx context.Context, address string, limit int) ([]byte, error) {
	request, err := http.NewRequestWithContext(ctx, http.MethodGet, address, nil)
	if err != nil {
		return nil, err
	}
	response, err := engine.downloader.client.Do(request)
	if err != nil {
		return nil, err
	}
	defer response.Body.Close()
	if response.StatusCode != http.StatusOK {
		return nil, mirror.StatusError(response)
	}
	return readLimitedBody(response.Body, limit)
}

func readLimitedBody(reader io.Reader, limit int) ([]byte, error) {
	raw, err := io.ReadAll(io.LimitReader(reader, int64(limit)+1))
	if err != nil {
		return nil, err
	}
	if len(raw) > limit {
		if limit >= 1<<20 {
			return nil, fmt.Errorf("文件超过 %d MB", limit>>20)
		}
		return nil, fmt.Errorf("文件超过 %d KB", limit>>10)
	}
	return raw, nil
}

func readModulePackage(file string) ([]byte, error) {
	handle, err := os.Open(file)
	if err != nil {
		return nil, errors.New("无法读取所选文件")
	}
	defer handle.Close()
	info, err := handle.Stat()
	if err != nil {
		return nil, errors.New("无法读取所选文件")
	}
	if info.IsDir() {
		manifest, err := readModuleDirectoryFile(file, moduleManifest, moduleManifestBytes)
		if err != nil {
			return nil, err
		}
		code, err := readModuleDirectoryFile(file, moduleEntry, moduleEntryBytes)
		if err != nil {
			return nil, err
		}
		return zipModuleFiles(manifest, code)
	}
	raw, err := io.ReadAll(io.LimitReader(handle, modulePackageBytes+1))
	if err != nil {
		return nil, errors.New("无法读取所选文件")
	}
	if len(raw) > modulePackageBytes {
		return nil, fmt.Errorf("安装包超过 %d MB", modulePackageBytes>>20)
	}
	return raw, nil
}

func readModuleDirectoryFile(folder, name string, limit int) ([]byte, error) {
	file := filepath.Join(folder, name)
	info, err := os.Lstat(file)
	if err != nil || !info.Mode().IsRegular() {
		return nil, fmt.Errorf("无法读取 %s", name)
	}
	handle, err := os.Open(file)
	if err != nil {
		return nil, fmt.Errorf("无法读取 %s", name)
	}
	defer handle.Close()
	return readLimitedBody(handle, limit)
}

func unpackModule(raw []byte) (*jsModule, error) {
	modules, err := unpackModules(raw)
	if err != nil {
		return nil, err
	}
	if len(modules) != 1 {
		return nil, fmt.Errorf("安装包里包含 %d 个模块，请用批量安装", len(modules))
	}
	return modules[0], nil
}

func unpackModules(raw []byte) ([]*jsModule, error) {
	packages, err := modulePackageFiles(raw)
	if err != nil {
		return nil, err
	}
	modules := make([]*jsModule, 0, len(packages))
	for _, pack := range packages {
		module, err := parseModule(pack.manifest, pack.code)
		if err != nil {
			return nil, err
		}
		modules = append(modules, module)
	}
	return modules, nil
}

type modulePackage struct {
	manifest []byte
	code     []byte
}

func modulePackageFiles(raw []byte) ([]modulePackage, error) {
	archive, err := zip.NewReader(bytes.NewReader(raw), int64(len(raw)))
	if err != nil {
		return nil, errors.New("安装包不是有效的 zip 文件")
	}
	files := map[string]*zip.File{}
	var prefixes []string
	for _, file := range archive.File {
		name := strings.TrimPrefix(strings.ReplaceAll(file.Name, `\`, "/"), "./")
		files[name] = file
		if name == moduleManifest {
			prefixes = append(prefixes, "")
		} else if folder, base := path.Split(name); base == moduleManifest && strings.Count(folder, "/") == 1 {
			prefixes = append(prefixes, folder)
		}
	}
	if len(prefixes) == 0 {
		return nil, fmt.Errorf("安装包根目录或文件夹里应有 %s 和 %s", moduleManifest, moduleEntry)
	}
	sort.Strings(prefixes)
	packages := make([]modulePackage, 0, len(prefixes))
	for _, prefix := range prefixes {
		manifest, err := readPackageFile(files[prefix+moduleManifest], moduleManifestBytes)
		if err != nil {
			return nil, err
		}
		code, err := readPackageFile(files[prefix+moduleEntry], moduleEntryBytes)
		if err != nil {
			return nil, err
		}
		packages = append(packages, modulePackage{manifest: manifest, code: code})
	}
	return packages, nil
}

func readPackageFile(file *zip.File, limit int) ([]byte, error) {
	if file == nil {
		return nil, fmt.Errorf("安装包里缺少 %s", moduleEntry)
	}
	if file.UncompressedSize64 > uint64(limit) {
		return nil, fmt.Errorf("%s 超过 %d KB", path.Base(file.Name), limit>>10)
	}
	reader, err := file.Open()
	if err != nil {
		return nil, fmt.Errorf("无法解压 %s", path.Base(file.Name))
	}
	defer reader.Close()
	data, err := io.ReadAll(io.LimitReader(reader, int64(limit)+1))
	if err != nil {
		return nil, fmt.Errorf("无法解压 %s", path.Base(file.Name))
	}
	if len(data) > limit {
		return nil, fmt.Errorf("%s 超过 %d KB", path.Base(file.Name), limit>>10)
	}
	return data, nil
}
