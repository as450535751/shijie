package core

import (
	"context"
	"errors"
	"net/url"
	"strings"
	"sync"
	"unicode"
	"unsafe"

	"golang.org/x/sys/windows"
	"golang.org/x/sys/windows/registry"
)

func platformSystemProxy() nativeSystemProxy {
	var result nativeSystemProxy
	key, err := registry.OpenKey(registry.CURRENT_USER, `Software\Microsoft\Windows\CurrentVersion\Internet Settings`, registry.QUERY_VALUE)
	if err != nil {
		return result
	}
	defer key.Close()
	pac, _, _ := key.GetStringValue("AutoConfigURL")
	result.PAC, result.PACURL = pac != "", pac
	enabled, _, _ := key.GetIntegerValue("ProxyEnable")
	if enabled == 0 {
		return result
	}
	server, _, _ := key.GetStringValue("ProxyServer")
	bypass, _, _ := key.GetStringValue("ProxyOverride")
	result.Bypass = strings.Split(bypass, ";")
	result.HTTP, result.HTTPS = windowsProxyAddresses(server)
	return result
}

func windowsProxyAddresses(server string) (httpAddress, httpsAddress string) {
	parts := strings.FieldsFunc(server, func(r rune) bool { return r == ';' || unicode.IsSpace(r) })
	for _, part := range parts {
		protocol, address, separate := strings.Cut(part, "=")
		if !separate {
			address, protocol = protocol, ""
		}
		if address == "" {
			continue
		}
		if !strings.Contains(address, "://") {
			prefix := "http://"
			if protocol == "socks" {
				prefix = "socks5://"
			}
			address = prefix + address
		}
		switch protocol {
		case "http":
			httpAddress = address
		case "https":
			httpsAddress = address
		case "", "socks":
			if httpAddress == "" {
				httpAddress = address
			}
			if httpsAddress == "" {
				httpsAddress = address
			}
		}
	}
	return httpAddress, httpsAddress
}

const (
	winhttpAccessTypeNoProxy       = 1
	winhttpAccessTypeNamedProxy    = 3
	winhttpAutoproxyConfigURL      = 2
	winhttpAutoproxyNoCacheClient  = 0x00080000
	winhttpAutoproxyNoCacheService = 0x00100000
)

type winhttpAutoproxyOptions struct {
	flags                 uint32
	autoDetectFlags       uint32
	autoConfigURL         *uint16
	reserved              uintptr
	reservedFlags         uint32
	autoLogonIfChallenged int32
}

type winhttpProxyInfo struct {
	accessType  uint32
	proxy       *uint16
	proxyBypass *uint16
}

type pacResult struct {
	proxy *url.URL
	err   error
}

type pacKey struct {
	script *pacScript
	target string
}

type pacResolver func(*pacScript, *url.URL) (*url.URL, error)

type pacLookup struct {
	done    chan struct{}
	result  pacResult
	waiters int
	started bool
}

var (
	winhttpDLL                = windows.NewLazySystemDLL("winhttp.dll")
	procWinHttpOpen           = winhttpDLL.NewProc("WinHttpOpen")
	procWinHttpSetTimeouts    = winhttpDLL.NewProc("WinHttpSetTimeouts")
	procWinHttpGetProxyForUrl = winhttpDLL.NewProc("WinHttpGetProxyForUrl")
	procGlobalFree            = windows.NewLazySystemDLL("kernel32.dll").NewProc("GlobalFree")

	pacSlots = make(chan struct{}, 16)
	pacCache = struct {
		sync.Mutex
		scripts map[string]*pacScript
		pending map[pacKey]*pacLookup
	}{scripts: map[string]*pacScript{}, pending: map[pacKey]*pacLookup{}}

	pacSession = sync.OnceValues(func() (uintptr, error) {
		agent, err := windows.UTF16PtrFromString("duanju")
		if err != nil {
			return 0, err
		}
		handle, _, callErr := procWinHttpOpen.Call(uintptr(unsafe.Pointer(agent)), winhttpAccessTypeNoProxy, 0, 0, 0)
		if handle == 0 {
			return 0, callErr
		}
		procWinHttpSetTimeouts.Call(handle, 5000, 5000, 5000, 5000)
		return handle, nil
	})
)

func resetPlatformPACCache() {
	pacCache.Lock()
	for _, lookup := range pacCache.pending {
		lookup.result.err = errNetworkChanged
		close(lookup.done)
	}
	clear(pacCache.pending)
	for _, script := range pacCache.scripts {
		script.retireLocked()
	}
	pacCache.Unlock()
}

func platformPACProxy(ctx context.Context, script string, target *url.URL) (*url.URL, error) {
	return cachedPACProxy(ctx, script, target, winhttpPACProxy)
}

func cachedPACProxy(ctx context.Context, script string, target *url.URL, resolve pacResolver) (*url.URL, error) {
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	normalized := *target
	normalized.Host = strings.ToLower(target.Host)
	name := normalized.String()
	pacCache.Lock()
	key := pacKey{pacScriptLocked(script), name}
	if cached, ok := key.script.results[key.target]; ok {
		pacCache.Unlock()
		return cached.proxy, cached.err
	}
	lookup := pacCache.pending[key]
	if lookup == nil {
		lookup = &pacLookup{done: make(chan struct{})}
		pacCache.pending[key] = lookup
		snapshot := *target
		key.script.lookups.Go(func() { lookup.run(key, snapshot, resolve) })
	}
	lookup.waiters++
	pacCache.Unlock()
	select {
	case <-lookup.done:
		return lookup.result.proxy, lookup.result.err
	case <-ctx.Done():
		pacCache.Lock()
		lookup.waiters--
		if lookup.waiters == 0 && !lookup.started && pacCache.pending[key] == lookup {
			delete(pacCache.pending, key)
			close(lookup.done)
		}
		pacCache.Unlock()
		return nil, ctx.Err()
	}
}

func (lookup *pacLookup) run(key pacKey, target url.URL, resolve pacResolver) {
	select {
	case pacSlots <- struct{}{}:
		defer func() { <-pacSlots }()
	case <-lookup.done:
		return
	}
	pacCache.Lock()
	if pacCache.pending[key] != lookup {
		pacCache.Unlock()
		return
	}
	lookup.started = true
	pacCache.Unlock()
	proxy, err := resolve(key.script, &target)
	pacCache.Lock()
	defer pacCache.Unlock()
	if pacCache.pending[key] != lookup {
		return
	}
	delete(pacCache.pending, key)
	if len(key.script.results) >= 256 {
		clear(key.script.results)
	}
	lookup.result = pacResult{proxy: proxy, err: err}
	key.script.results[key.target] = lookup.result
	close(lookup.done)
}

func winhttpPACProxy(script *pacScript, target *url.URL) (*url.URL, error) {
	session, err := pacSession()
	if err != nil {
		return nil, err
	}
	redirect, err := script.redirectURL()
	if err != nil {
		return nil, err
	}
	scriptPointer, err := windows.UTF16PtrFromString(redirect)
	if err != nil {
		return nil, err
	}
	targetPointer, err := windows.UTF16PtrFromString(target.String())
	if err != nil {
		return nil, err
	}
	options := winhttpAutoproxyOptions{
		flags:         winhttpAutoproxyConfigURL | winhttpAutoproxyNoCacheClient | winhttpAutoproxyNoCacheService,
		autoConfigURL: scriptPointer, autoLogonIfChallenged: 1,
	}
	var info winhttpProxyInfo
	ok, _, callErr := procWinHttpGetProxyForUrl.Call(session, uintptr(unsafe.Pointer(targetPointer)),
		uintptr(unsafe.Pointer(&options)), uintptr(unsafe.Pointer(&info)))
	if ok == 0 {
		return nil, callErr
	}
	defer func() {
		for _, pointer := range []*uint16{info.proxy, info.proxyBypass} {
			if pointer != nil {
				procGlobalFree.Call(uintptr(unsafe.Pointer(pointer)))
			}
		}
	}()
	if info.accessType != winhttpAccessTypeNamedProxy || info.proxy == nil {
		return nil, nil
	}
	httpAddress, httpsAddress := windowsProxyAddresses(windows.UTF16PtrToString(info.proxy))
	address := httpAddress
	if target.Scheme == "https" {
		address = httpsAddress
	}
	if address == "" {
		return nil, errors.New("自动代理脚本没有返回可用代理")
	}
	return url.Parse(address)
}
