package core

import (
	"net/http"
	"net/url"
	"strings"
	"time"
)

var webViewLocalClient = &http.Client{Timeout: 25 * time.Second}

func (engine *nativeEngine) sourceChallengeURL(source, origin string) string {
	id := canonicalProviderSource(source)
	if engine.downloader == nil || id == "" {
		return ""
	}
	provider, exists := engine.downloader.provider(id)
	if !exists {
		return ""
	}
	descriptor := provider.Descriptor()
	candidates := []string{origin, engine.downloader.providerBaseURL(id), descriptor.BaseURL}
	candidates = append(candidates, descriptor.Aliases...)
	candidates = append(candidates, descriptor.Hosts...)
	for _, candidate := range candidates {
		candidate = strings.TrimSpace(candidate)
		if candidate == "" || strings.HasPrefix(candidate, "*") || strings.HasPrefix(candidate, ".") {
			continue
		}
		if !strings.Contains(candidate, "://") {
			candidate = "https://" + candidate
		}
		address, err := url.Parse(candidate)
		if err != nil || address.Scheme != "https" || address.Hostname() == "" || address.User != nil {
			continue
		}
		site := ProviderMediaOrigin(address)
		if module, ok := provider.(*jsProvider); ok {
			if _, allowedErr := module.allowedAddress(site); allowedErr == nil {
				return site + "/"
			}
		} else if ProviderSourceForURL(site) == id || nativeSameOriginURLs(site, descriptor.BaseURL) {
			return site + "/"
		}
	}
	return ""
}
