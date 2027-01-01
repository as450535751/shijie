package core

import (
	"archive/zip"
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"net/url"
	"regexp"
	"strings"
	"time"

	"duanjuapp/native/core/internal/mirror"
)

const (
	moduleIndexFormat  = 1
	moduleIndexBytes   = 1 << 20
	moduleFetchTimeout = 20 * time.Second
)

var (
	errInvalidModuleIndex = errors.New("模块仓库索引格式无效，请检查订阅地址")

	// 默认不内置任何在线仓库，由用户自行添加。保留此变量供测试覆盖。
	moduleIndexAddresses = []string{}
	// 模块文件的下载地址模板，按顺序回落。
	// 与 moduleIndexAddresses 保持同一批镜像：只靠直连在国内基本装不上。
	moduleFileAddresses = []string{
		"https://raw.githubusercontent.com/%s/%s/%s",
		"https://cdn.jsdelivr.net/gh/%s@%s/%s",
		"https://fastly.jsdelivr.net/gh/%s@%s/%s",
		"https://testingcf.jsdelivr.net/gh/%s@%s/%s",
		"https://gh-proxy.org/https://raw.githubusercontent.com/%s/%s/%s",
		"https://gh-proxy.com/https://raw.githubusercontent.com/%s/%s/%s",
		"https://edgeone.gh-proxy.org/https://raw.githubusercontent.com/%s/%s/%s",
		"https://ghfast.top/https://raw.githubusercontent.com/%s/%s/%s",
	}
	// 索引的候选地址模板（%s=owner/repo，%s=分支）
	indexAddressPatterns = []string{
		"https://raw.githubusercontent.com/%s/%s/index.json",
		"https://cdn.jsdelivr.net/gh/%s@%s/index.json",
		"https://fastly.jsdelivr.net/gh/%s@%s/index.json",
		"https://testingcf.jsdelivr.net/gh/%s@%s/index.json",
		"https://gh-proxy.org/https://raw.githubusercontent.com/%s/%s/index.json",
		"https://gh-proxy.com/https://raw.githubusercontent.com/%s/%s/index.json",
		"https://edgeone.gh-proxy.org/https://raw.githubusercontent.com/%s/%s/index.json",
		"https://ghfast.top/https://raw.githubusercontent.com/%s/%s/index.json",
	}
	githubRepoPattern = regexp.MustCompile(`(?i)^https://github\.com/([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+?)(?:\.git)?/?$`)
	// 裸的 owner/repo
	bareRepoPattern = regexp.MustCompile(`^([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+)$`)
	moduleIndexRepo = regexp.MustCompile(`^[A-Za-z0-9-]+/[A-Za-z0-9._-]+$`)
	moduleIndexTag  = regexp.MustCompile(`^v\d+\.\d+\.\d+$`)
	moduleIndexHash = regexp.MustCompile(`^[0-9a-f]{64}$`)
)

type moduleIndexEntry struct {
	ID          string `json:"id"`
	Name        string `json:"name"`
	Version     string `json:"version"`
	Description string `json:"description"`
	API         int    `json:"api"`
	Adult       bool   `json:"adult"`
	Repo        string `json:"repo"`
	Tag         string `json:"tag"`
	// Path 是模块在仓库里的子目录（如 modules/xxx）。官方索引把文件放根目录，
	// 第三方索引常用子目录，留空时按根目录处理。
	Path    string            `json:"path,omitempty"`
	SHA256  map[string]string `json:"sha256"`
	Bundled bool              `json:"bundled,omitempty"`
}

func (entry moduleIndexEntry) usable() bool {
	return entry.API >= moduleMinAPIVersion && entry.API <= moduleAPIVersion && moduleIDPattern.MatchString(entry.ID) && strings.TrimSpace(entry.Name) != "" &&
		moduleIndexRepo.MatchString(entry.Repo) && moduleIndexTag.MatchString(entry.Tag) &&
		moduleIndexHash.MatchString(entry.SHA256[moduleManifest]) && moduleIndexHash.MatchString(entry.SHA256[moduleEntry])
}

func prefersIndexEntry(candidate, existing moduleIndexEntry) bool {
	if candidate.API != existing.API {
		return candidate.API > existing.API
	}
	return newerModuleVersion(candidate.Version, existing.Version)
}

func parseModuleIndex(raw []byte) ([]moduleIndexEntry, error) {
	var index struct {
		Format  int                `json:"format"`
		Modules []moduleIndexEntry `json:"modules"`
	}
	if err := json.Unmarshal(raw, &index); err != nil || index.Format < moduleIndexFormat || index.Modules == nil {
		return nil, errInvalidModuleIndex
	}
	if index.Format > moduleIndexFormat {
		return nil, fmt.Errorf("索引格式为第 %d 版，请更新应用", index.Format)
	}
	entries := []moduleIndexEntry{}
	positions := map[string]int{}
	for _, entry := range index.Modules {
		if !entry.usable() {
			continue
		}
		if pos, exists := positions[entry.ID]; exists {
			if prefersIndexEntry(entry, entries[pos]) {
				entries[pos] = entry
			}
			continue
		}
		positions[entry.ID] = len(entries)
		entries = append(entries, entry)
	}
	return entries, nil
}

// moduleIndex 读取索引。mirrorURL 非空时只用它（自定义仓库），
// 否则按 moduleIndexAddresses 顺序回落。第二个返回值是命中的镜像下标。
func (engine *nativeEngine) moduleIndex(ctx context.Context, mirrorURL ...string) ([]moduleIndexEntry, int, error) {
	addresses := moduleIndexAddresses
	custom := ""
	if len(mirrorURL) > 0 {
		custom = strings.TrimSpace(mirrorURL[0])
	}
	if custom != "" {
		addresses = expandIndexAddresses(custom)
	}
	if len(addresses) == 0 {
		return nil, 0, errors.New("未配置模块仓库，请先添加仓库地址")
	}
	branches := indexRepository(custom) != ""
	var failures []string
	for i := 0; i < len(addresses); i++ {
		if ctx.Err() != nil {
			return nil, 0, ctx.Err()
		}
		attempt, cancel := mirror.Attempt(ctx, i, len(addresses))
		raw, err := engine.fetchModuleResource(attempt, addresses[i], moduleIndexBytes)
		cancel()
		if ctx.Err() != nil {
			return nil, 0, ctx.Err()
		}
		slot := i
		if branches {
			slot %= len(indexAddressPatterns)
		}
		if err == nil {
			var entries []moduleIndexEntry
			if entries, err = parseModuleIndex(raw); err == nil {
				return entries, slot, nil
			}
		}
		failures = append(failures, mirror.Message(err))
		badMirror := slot > 0 && (errors.Is(err, errInvalidModuleIndex) || mirror.NotFound(err))
		if custom == "" || mirror.Retryable(err) || badMirror {
			continue
		}
		if branches && i == 0 && mirror.NotFound(err) {
			i = len(indexAddressPatterns) - 1
			continue
		}
		break
	}
	if len(failures) == 1 {
		return nil, 0, fmt.Errorf("读取模块索引失败：%s", failures[0])
	}
	if custom != "" {
		return nil, 0, fmt.Errorf("读取模块索引失败（自定义仓库，已尝试 %d 个地址）：%s",
			len(failures), briefFailures(failures))
	}
	return nil, 0, fmt.Errorf("读取模块索引失败（%d 个镜像均不可用）：%s",
		len(failures), briefFailures(failures))
}

func (engine *nativeEngine) repositoryIndex(ctx context.Context, address string) (map[string]any, error) {
	entries, used, err := engine.moduleIndex(ctx, address)
	if err != nil {
		return nil, err
	}
	result := map[string]any{"items": entries}
	if used > 0 {
		result["mirrorNotice"] = "已自动切换到可用镜像，模块仓库加载成功"
	}
	return result, nil
}

// briefFailures 只保留前两条错误，避免把十几条拼成一堵墙。
func briefFailures(failures []string) string {
	if len(failures) == 0 {
		return "未知原因"
	}
	shown := failures
	if len(shown) > 2 {
		shown = shown[:2]
	}
	text := strings.Join(shown, "；")
	if len(failures) > 2 {
		text += fmt.Sprintf(" 等 %d 条", len(failures))
	}
	return text
}

func indexRepository(text string) string {
	matched := githubRepoPattern.FindStringSubmatch(text)
	if matched == nil {
		matched = bareRepoPattern.FindStringSubmatch(text)
	}
	if matched == nil || matched[1] == "." || matched[1] == ".." || matched[2] == "." || matched[2] == ".." {
		return ""
	}
	return matched[1] + "/" + matched[2]
}

func expandIndexAddresses(input string) []string {
	text := strings.TrimSpace(input)
	if text == "" {
		return nil
	}

	parsed, err := url.Parse(text)
	if err != nil {
		return []string{text}
	}
	if strings.HasSuffix(strings.ToLower(parsed.Path), ".json") {
		out := []string{text}
		if repo, ref, file, ok := mirror.GitHubFile(text); ok && len(moduleFileAddresses) > 1 {
			for _, pattern := range moduleFileAddresses[1:] {
				out = append(out, fmt.Sprintf(pattern, repo, ref, file))
			}
		}
		return out
	}
	repo := indexRepository(text)
	if repo == "" {
		if parsed.RawQuery != "" || parsed.ForceQuery || parsed.Fragment != "" || parsed.User != nil {
			return []string{text}
		}
		return []string{strings.TrimRight(text, "/") + "/index.json"}
	}

	// 常见分支名都试一遍：main 优先，其次 master
	branches := []string{"main", "master"}
	out := make([]string, 0, len(branches)*8)
	for _, branch := range branches {
		for _, pattern := range indexAddressPatterns {
			out = append(out, fmt.Sprintf(pattern, repo, branch))
		}
	}
	return out
}

// moduleStore 返回已安装判断与更新检测用的完整索引。
//
// 自定义仓库只是「补充」而不是「替换」：用户可能同时用着官方索引里的
// 模块和自己仓库里的模块，只读一个会让另一批模块永远检测不到更新。
// 合并时自定义仓库优先（同 id 取自定义，允许用户覆盖官方版本）。
func (engine *nativeEngine) moduleStore(ctx context.Context, mirrorURL ...string) (map[string]any, error) {
	custom := ""
	if len(mirrorURL) > 0 {
		custom = strings.TrimSpace(mirrorURL[0])
	}
	if custom != "" {
		return engine.mergedModuleStore(ctx, custom)
	}
	if len(moduleIndexAddresses) == 0 {
		// 没有默认仓库：只返回内置模块（当前构建为空）。
		return map[string]any{"items": bundledIndexEntries()}, nil
	}
	entries, _, err := engine.moduleIndex(ctx, mirrorURL...)
	bundled := bundledIndexEntries()
	if err != nil && len(bundled) == 0 {
		return nil, err
	}
	items := append(bundled, entries...)
	result := map[string]any{"items": items}
	if err != nil {
		result["warning"] = err.Error()
	}
	return result, nil
}

// mergedModuleStore 把自定义仓库和官方索引合并。
// 同 id 以自定义仓库为准；任一方失败都不影响另一方。
func (engine *nativeEngine) mergedModuleStore(ctx context.Context, custom string) (map[string]any, error) {
	customEntries, _, customErr := engine.moduleIndex(ctx, custom)
	var officialEntries []moduleIndexEntry
	var officialErr error
	if len(moduleIndexAddresses) > 0 {
		officialEntries, _, officialErr = engine.moduleIndex(ctx)
	}

	merged := make([]moduleIndexEntry, 0, len(customEntries)+len(officialEntries))
	seen := make(map[string]bool, len(customEntries))
	for _, entry := range customEntries {
		merged = append(merged, entry)
		seen[entry.ID] = true
	}
	for _, entry := range officialEntries {
		if seen[entry.ID] {
			continue
		}
		merged = append(merged, entry)
	}

	bundled := bundledIndexEntries()
	items := append(bundled, merged...)
	result := map[string]any{"items": items}

	// 有自定义仓库失败且没有其他可用来源时报错；只挂一边时给出提示但仍然可用。
	switch {
	case customErr != nil:
		if len(officialEntries) == 0 && len(bundled) == 0 {
			return nil, customErr
		}
		if len(officialEntries) > 0 {
			result["warning"] = "自定义仓库读取失败，已回退官方索引：" + customErr.Error()
		} else {
			result["warning"] = "自定义仓库读取失败：" + customErr.Error()
		}
	case officialErr != nil:
		result["warning"] = "官方索引读取失败，仅显示自定义仓库：" + officialErr.Error()
	}
	return result, nil
}

func (engine *nativeEngine) indexedModulePackage(ctx context.Context, id string, bundled bool, mirrorURL ...string) ([]byte, error) {
	if bundled {
		modules, _ := readBundledModules()
		if modules[id].raw == nil {
			return nil, fmt.Errorf("安装包没有内置 %s", id)
		}
		return zipModuleFiles(modules[id].raw, modules[id].code)
	}
	if len(mirrorURL) == 0 {
		mirrorURL = []string{""}
	}
	var lastErr error
	for _, source := range mirrorURL {
		entries, mirror, err := engine.moduleIndex(ctx, source)
		if err != nil {
			lastErr = err
			continue
		}
		for _, entry := range entries {
			if entry.ID != id {
				continue
			}
			raw, err := engine.packageFromEntry(ctx, entry, mirror)
			if err == nil {
				return raw, nil
			}
			lastErr = err
		}
	}
	if lastErr != nil {
		return nil, lastErr
	}
	return nil, fmt.Errorf("模块索引里没有 %s", id)
}

// packageFromEntry 按索引条目下载 manifest 与 main.js 并打成 zip。
func (engine *nativeEngine) packageFromEntry(ctx context.Context, entry moduleIndexEntry, mirror int) ([]byte, error) {
	manifest, err := engine.fetchIndexedFile(ctx, entry, mirror, moduleManifest, moduleManifestBytes)
	if err != nil {
		return nil, err
	}
	code, err := engine.fetchIndexedFile(ctx, entry, mirror, moduleEntry, moduleEntryBytes)
	if err != nil {
		return nil, err
	}
	return zipModuleFiles(manifest, code)
}

func (engine *nativeEngine) fetchIndexedFile(ctx context.Context, entry moduleIndexEntry, mirror int, name string, limit int) ([]byte, error) {
	var failures []string
	file := name
	if sub := strings.Trim(entry.Path, "/"); sub != "" {
		file = sub + "/" + name
	}
	start := 0
	if mirror > 0 && mirror < len(moduleFileAddresses) {
		start = mirror
	}
	for step := 0; step < len(moduleFileAddresses); step++ {
		pattern := moduleFileAddresses[(start+step)%len(moduleFileAddresses)]
		data, err := engine.fetchModuleResource(ctx, fmt.Sprintf(pattern, entry.Repo, entry.Tag, file), limit)
		if err == nil {
			sum := sha256.Sum256(data)
			if hex.EncodeToString(sum[:]) == entry.SHA256[name] {
				return data, nil
			}
			err = errors.New("文件校验不符")
		}
		failures = append(failures, err.Error())
	}
	return nil, fmt.Errorf("下载 %s 的 %s 失败（已试 %d 个镜像）：%s",
		entry.Name, name, len(failures), briefFailures(failures))
}

func (engine *nativeEngine) fetchModuleResource(ctx context.Context, address string, limit int) ([]byte, error) {
	ctx, cancel := context.WithTimeout(ctx, moduleFetchTimeout)
	defer cancel()
	return engine.fetchLimited(ctx, address, limit)
}

func zipModuleFiles(manifest, code []byte) ([]byte, error) {
	var buffer bytes.Buffer
	archive := zip.NewWriter(&buffer)
	for _, file := range []struct {
		name string
		data []byte
	}{{moduleManifest, manifest}, {moduleEntry, code}} {
		writer, err := archive.Create(file.name)
		if err != nil {
			return nil, err
		}
		if _, err := writer.Write(file.data); err != nil {
			return nil, err
		}
	}
	if err := archive.Close(); err != nil {
		return nil, err
	}
	return buffer.Bytes(), nil
}
