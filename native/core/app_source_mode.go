package core

import (
	"errors"
	"strings"
)

// setSourceNetworkMode 把「每个站源 follow/direct/proxy」的语义落到既有存储上。
//
// 若另起一张 map[string]string 只记 mode 不记地址，会和既有的
// SourceProxies map[string]nativeSourceProxy 形成双存储 —— 后者是超集
// （mode + url，带 validateProxy 校验，且真正作用于 proxyRouter.sources 路由）。
// 双存储的后果是 UI 改一处、生效走另一处。
// 所以这里把 mode 语义映射到既有的 SourceProxies 上，不新增存储。
func (engine *nativeEngine) setSourceNetworkMode(source, mode string) (nativeResourceSettings, error) {
	id := strings.ToLower(strings.TrimSpace(source))
	m := strings.ToLower(strings.TrimSpace(mode))
	if id == "" {
		return nativeResourceSettings{}, errors.New("站源标识无效")
	}
	if m == "" {
		m = "follow"
	}
	engine.settingsMu.Lock()
	settings := engine.settings
	if settings.ProxyMode == "" {
		settings = defaultResourceSettings()
	}
	next := make(map[string]nativeSourceProxy, len(settings.SourceProxies)+1)
	for key, value := range settings.SourceProxies {
		next[key] = value
	}
	switch m {
	case "follow":
		delete(next, id)
	case "direct":
		next[id] = nativeSourceProxy{Mode: "direct"}
	case "proxy":
		// 沿用全局手动代理地址；没有手动代理时退回跟随全局，避免「选了代理却没代理」
		if settings.ProxyMode != "manual" || strings.TrimSpace(settings.ProxyURL) == "" {
			delete(next, id)
			break
		}
		next[id] = nativeSourceProxy{Mode: "manual", URL: settings.ProxyURL}
	default:
		engine.settingsMu.Unlock()
		return nativeResourceSettings{}, errors.New("站源网络策略无效")
	}
	settings.SourceProxies = next
	engine.settingsMu.Unlock()
	return engine.saveResourceSettings(settings)
}
