package core

import (
	"bufio"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"mime"
	"net/http"
	"net/url"
	"os"
	"sort"
	"strings"
	"time"
)

type moduleFetchTraceKey struct{}

type moduleFetchTrace func(method, address string, started time.Time, response HTTPResponse, err error)

type moduleDebugSession struct {
	until   time.Time
	window  time.Time
	count   int
	preview string
	active  bool
}

func (engine *nativeEngine) moduleDiagnostics(source, command string) (any, error) {
	p, ok := engine.downloader.provider(source)
	if !ok {
		return nil, errNativeBuildSource
	}
	log := engine.downloader.diagnostics
	if command == "start" {
		log.modulesMu.Lock()
		if log.moduleDebug == nil {
			log.moduleDebug = map[string]moduleDebugSession{}
		}
		for id, entry := range log.moduleDebug {
			if time.Now().After(entry.until) {
				delete(log.moduleDebug, id)
			}
		}
		log.moduleDebug[source] = moduleDebugSession{until: time.Now().Add(2 * time.Minute), active: true}
		log.modulesMu.Unlock()
		return map[string]bool{"ok": true}, nil
	}
	if command == "stop" {
		log.modulesMu.Lock()
		if session, ok := log.moduleDebug[source]; ok {
			session.active = false
			log.moduleDebug[source] = session
		}
		log.modulesMu.Unlock()
		return map[string]bool{"ok": true}, nil
	}
	var saved, cached []string
	if js, ok := p.(*jsProvider); ok {
		var err error
		saved, cached, err = engine.moduleStateKeys(js, command == "clearState")
		if err != nil {
			return nil, err
		}
	}
	log.modulesMu.Lock()
	session := log.moduleDebug[source]
	log.modulesMu.Unlock()
	preview := ""
	if time.Now().Before(session.until) {
		preview = session.preview
	}
	return map[string]any{"items": log.moduleEvents(source), "saved": saved, "cached": cached, "preview": preview}, nil
}

func (engine *nativeEngine) moduleStateKeys(p *jsProvider, erase bool) ([]string, []string, error) {
	if erase && p.module.manifest.HostRotation {
		if err := p.clearSiteGrant(); err != nil {
			return nil, nil, err
		}
	}
	p.stateMu.Lock()
	defer p.stateMu.Unlock()
	source := p.module.manifest.ID
	prefix := moduleStatePrefix + source + "-"
	dir := engine.downloader.cfg.dataDir
	if dir == "" {
		return nil, nil, errors.New("应用数据目录无效")
	}
	entries, err := os.ReadDir(dir)
	if err != nil && !errors.Is(err, os.ErrNotExist) {
		return nil, nil, err
	}
	descriptors := registeredDescriptors()
	var saved, cached []string
	for _, entry := range entries {
		key, ok := strings.CutPrefix(entry.Name(), prefix)
		if !ok || key == "" || reservedSiteKey(key) || !entry.Type().IsRegular() {
			continue
		}
		otherPrefix := false
		for _, desc := range descriptors {
			if strings.HasPrefix(desc.ID, source+"-") &&
				strings.HasPrefix(entry.Name(), moduleStatePrefix+desc.ID+"-") {
				otherPrefix = true
				break
			}
		}
		if otherPrefix {
			continue
		}
		saved = append(saved, key)
		if erase {
			if err := engine.downloader.SaveState(entry.Name(), nil); err != nil {
				return nil, nil, err
			}
		}
	}
	p.cacheMu.Lock()
	for key := range p.cache {
		cached = append(cached, key)
	}
	if erase {
		clear(p.cache)
	}
	p.cacheMu.Unlock()
	sort.Strings(cached)
	if erase {
		return nil, nil, nil
	}
	return saved, cached, nil
}

func (log *diagnosticLog) moduleEvents(source string) []diagnosticEvent {
	var items []diagnosticEvent
	log.mu.Lock()
	defer log.mu.Unlock()
	for _, path := range []string{log.path + ".1", log.path} {
		file, err := os.Open(path)
		if err != nil {
			continue
		}
		offset, err := file.Seek(0, io.SeekEnd)
		if err != nil {
			_ = file.Close()
			continue
		}
		start := max(0, offset-128*1024)
		_, _ = file.Seek(start, io.SeekStart)
		reader := bufio.NewReader(io.LimitReader(file, offset-start))
		if start > 0 {
			_, _ = reader.ReadBytes('\n')
		}
		for {
			line, err := reader.ReadBytes('\n')
			if err != nil {
				break
			}
			var event diagnosticEvent
			if json.Unmarshal(line, &event) != nil || event.Source != source {
				continue
			}
			if event.Event == "module" || event.Event == "module_load" || event.Event == "cover_failed" || event.Event == "network.browser_request" || strings.HasPrefix(event.Event, "module.") {
				items = append(items, event)
			}
		}
		_ = file.Close()
	}
	if len(items) > 200 {
		items = items[len(items)-200:]
	}
	return items
}

func (p *jsProvider) logFetch(method, address string, started time.Time, response HTTPResponse, err error) {
	d, ok := p.host.(*Downloader)
	if !ok || d.diagnostics == nil {
		return
	}
	log, source, now := d.diagnostics, p.module.manifest.ID, time.Now()
	log.modulesMu.Lock()
	session := log.moduleDebug[source]
	if !session.active || now.After(session.until) {
		log.modulesMu.Unlock()
		return
	}
	second := now.Truncate(time.Second)
	if session.window != second {
		session.window, session.count = second, 0
	}
	if session.count >= 5 {
		log.modulesMu.Unlock()
		return
	}
	session.count++
	target, _ := url.Parse(address)
	var host string
	if target != nil {
		host = target.Hostname()
	}
	if method == "" {
		method = http.MethodGet
	}
	event := diagnosticEvent{
		Event: "module.fetch", Level: "info", Source: source, Host: host,
		Code: response.Code, HTTPStatus: response.Status, Protocol: response.Protocol,
		ResponseType: diagnosticMediaType(http.Header(response.Header)),
		ElapsedMS:    now.Sub(started).Milliseconds(), Blocked: response.Blocked, Oversized: response.Oversized,
		Message: strings.ToUpper(method),
	}
	if err != nil {
		event.Event, event.Level = "module.fetch_error", "error"
		if code := sourceErrorCode(err); code != "" {
			event.Code = code
		}
		var backoff *RequestBackoff
		event.Backoff = errors.As(err, &backoff)
		detail := diagnosticRequestFailure(err)
		event.Message += " · " + detail
		session.preview = strings.TrimSpace(host + " " + detail)
		if response.Status > 0 {
			session.preview += fmt.Sprintf("（HTTP %d）", response.Status)
		}
	}
	log.moduleDebug[source] = session
	log.modulesMu.Unlock()
	d.recordDiagnostic(event)
}

func diagnosticMediaType(header http.Header) string {
	mediaType, _, err := mime.ParseMediaType(header.Get("Content-Type"))
	if err != nil {
		return ""
	}
	return Truncate(mediaType, 128)
}

func diagnosticRequestFailure(err error) string {
	var network sourceNetworkError
	var status sourceResponseError
	var backoff *RequestBackoff
	switch {
	case errors.As(err, &network):
		return network.message
	case errors.As(err, &backoff):
		return "站源暂缓请求"
	case errors.As(err, &status):
		return FirstNonEmpty(status.reason, "站点返回 HTTP 错误")
	default:
		return "请求失败，请查看执行日志"
	}
}
