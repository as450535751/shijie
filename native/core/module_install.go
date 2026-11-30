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
)

const (
	modulePackageBytes  = 8 << 20
	moduleManifestBytes = 64 << 10
	modulePackageFolder = "module-packages"
)

var modulePackageToken = regexp.MustCompile(`^[0-9a-f]{32}$`)

type nativeModuleInfo struct {
	ID           string   `json:"id"`
	Name         string   `json:"name"`
	Version      string   `json:"version"`
	Description  string   `json:"description"`
	Hosts        []string `json:"hosts"`
	Capabilities []string `json:"capabilities"`
	Adult        bool     `json:"adult"`
	Installed    bool     `json:"installed"`
	Previous     string   `json:"previous,omitempty"`
	Token        string   `json:"token,omitempty"`
	Error        string   `json:"error,omitempty"`
}

func moduleInfo(manifest ModuleManifest) nativeModuleInfo {
	return nativeModuleInfo{ID: manifest.ID, Name: manifest.Name, Version: manifest.Version, Description: manifest.Description,
		Hosts: manifest.Hosts, Capabilities: manifest.Capabilities, Adult: *manifest.Adult}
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
	if err := os.RemoveAll(folder); err != nil {
		return nil, err
	}
	if err := os.MkdirAll(folder, 0o700); err != nil {
		return nil, err
	}
	infos := make([]nativeModuleInfo, 0, len(packages))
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
		_, _ = rand.Read(token)
		info := moduleInfo(module.manifest)
		info.Token = hex.EncodeToString(token)
		if err := writeModuleZip(filepath.Join(folder, info.Token+".zip"), pack.manifest, pack.code); err != nil {
			return nil, err
		}
		if installed, err := readModule(filepath.Join(engine.downloader.moduleRoot(), module.manifest.ID)); err == nil {
			info.Installed, info.Previous = true, installed.manifest.Version
		}
		infos = append(infos, info)
	}
	return map[string]any{"modules": infos}, nil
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
	loadedModules.Lock()
	defer loadedModules.Unlock()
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
	if err := os.RemoveAll(filepath.Join(d.moduleRoot(), name)); err != nil {
		return nil, err
	}
	if err := d.markBundledRemoved(name, true); err != nil {
		return nil, err
	}
	d.reloadModuleLocked(name)
	return map[string]any{"sources": engine.sourceList()}, nil
}

func (engine *nativeEngine) moduleRead(name string) (map[string]any, error) {
	if !moduleIDPattern.MatchString(name) {
		return nil, errors.New("模块标识无效")
	}
	root := filepath.Join(engine.downloader.moduleRoot(), name)
	manifest, err := os.ReadFile(filepath.Join(root, moduleManifest))
	if err != nil {
		return nil, errors.New("模块文件不存在，可能已被卸载")
	}
	code, err := os.ReadFile(filepath.Join(root, moduleEntry))
	if err != nil {
		return nil, errors.New("模块脚本不存在，可能已被卸载")
	}
	return map[string]any{
		"source":   name,
		"manifest": string(manifest),
		"code":     string(code),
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
	d := engine.downloader
	loadedModules.Lock()
	defer loadedModules.Unlock()
	if err := d.writeModuleLocked(name, rawManifest, []byte(code)); err != nil {
		return nil, err
	}
	d.reloadModuleLocked(name)
	if !registeredProviderSource(name) {
		return nil, errors.New("模块已写入但未能加载，检查脚本语法后重试；详见诊断日志")
	}
	return map[string]any{"source": name, "sources": engine.sourceList()}, nil
}

func (d *Downloader) writeModuleLocked(id string, manifest, code []byte) error {
	root := d.moduleRoot()
	temporary := filepath.Join(root, "."+id+".installing")
	if err := os.RemoveAll(temporary); err != nil {
		return err
	}
	if err := os.MkdirAll(temporary, 0o700); err != nil {
		return err
	}
	defer os.RemoveAll(temporary)
	if err := os.WriteFile(filepath.Join(temporary, moduleManifest), manifest, 0o600); err != nil {
		return err
	}
	if err := os.WriteFile(filepath.Join(temporary, moduleEntry), code, 0o600); err != nil {
		return err
	}
	target := filepath.Join(root, id)
	if err := os.RemoveAll(target); err != nil {
		return err
	}
	return os.Rename(temporary, target)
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
		return nil, fmt.Errorf("HTTP %d", response.StatusCode)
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
	raw, err := io.ReadAll(io.LimitReader(handle, modulePackageBytes+1))
	if err != nil {
		return nil, errors.New("无法读取所选文件")
	}
	if len(raw) > modulePackageBytes {
		return nil, fmt.Errorf("安装包超过 %d MB", modulePackageBytes>>20)
	}
	return raw, nil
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
