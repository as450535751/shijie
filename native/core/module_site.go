package core

import (
	"errors"
	"fmt"
	"net/netip"
	"net/url"
	"strings"
)

func (p *jsProvider) preferredSite() string {
	if p.module.manifest.HostRotation {
		if site := p.grant.Load(); site != nil {
			return *site
		}
		if site := p.site.Load(); site != nil {
			return *site
		}
		return ""
	}
	return p.host.PreferredSite(p.module.manifest.ID)
}

func (p *jsProvider) BaseURL() string {
	if site := p.preferredSite(); site != "" {
		return site
	}
	return p.module.manifest.BaseURL
}

func (p *jsProvider) rememberSite(raw string) error {
	if !p.module.manifest.HostRotation {
		return errors.New("模块清单未开启 hostRotation")
	}
	address, err := url.Parse(strings.TrimSpace(raw))
	if err != nil || address.User != nil || address.Scheme != "https" && address.Scheme != "http" ||
		address.Host != address.Hostname() || !validHealthProbeHost(address.Hostname()) || !strings.Contains(address.Hostname(), ".") {
		return errors.New("站点地址须为 HTTP 或 HTTPS 域名，且不带端口或凭据")
	}
	host := strings.ToLower(address.Hostname())
	if _, err := netip.ParseAddr(host); err == nil {
		return errors.New("站点地址须为域名")
	}
	if !p.module.allowsHost(host) {
		return fmt.Errorf("模块清单未声明访问 %s", host)
	}
	site := address.Scheme + "://" + host
	if old := p.site.Swap(&site); p.module.manifest.BrowserFingerprint && (old == nil || *old != site) {
		browserSiteRevision.Add(1)
	}
	return nil
}

func nativeSameOriginURLs(a, b string) bool {
	left, leftErr := url.Parse(a)
	right, rightErr := url.Parse(b)
	return leftErr == nil && rightErr == nil && ProviderMediaOrigin(left) == ProviderMediaOrigin(right)
}
