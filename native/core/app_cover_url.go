package core

import (
	"html"
	"net/url"
	"regexp"
	"strings"

	"golang.org/x/net/http/httpguts"
)

type coverRequestHeaders struct {
	referer   string
	userAgent string
	cookie    string
	origin    string
}

type coverBrowserRequestKey struct{}

type coverBrowserRequest struct {
	address   *url.URL
	userAgent string
	hasCookie bool
}

var coverHeaderSuffix = regexp.MustCompile(`(?i)@(referer|user-agent|cookie|origin)=`)

func NormalizeNativeCoverAddress(raw string) string {
	address, headers := parseNativeCoverAddress(raw)
	if address == nil {
		return ""
	}
	return escapeCoverHeaderMarkers(address.String()) + headers.suffix()
}

func (headers coverRequestHeaders) suffix() string {
	var suffix strings.Builder
	for _, field := range [...]struct{ name, value string }{
		{"Referer", headers.referer},
		{"User-Agent", headers.userAgent},
		{"Cookie", headers.cookie},
		{"Origin", headers.origin},
	} {
		if field.value != "" {
			suffix.WriteString("@" + field.name + "=" + field.value)
		}
	}
	return suffix.String()
}

func parseNativeCoverAddress(raw string) (*url.URL, coverRequestHeaders) {
	var headers coverRequestHeaders
	matches := coverHeaderSuffix.FindAllStringSubmatchIndex(raw, -1)
	for i, match := range matches {
		end := len(raw)
		if i+1 < len(matches) {
			end = matches[i+1][0]
		}
		value := strings.TrimSpace(raw[match[1]:end])
		if value == "" || !httpguts.ValidHeaderFieldValue(value) {
			continue
		}
		switch strings.ToLower(raw[match[2]:match[3]]) {
		case "referer":
			referer := nativeCoverURL(value)
			if referer == nil {
				if decoded, err := url.PathUnescape(value); err == nil {
					referer = nativeCoverURL(decoded)
				}
			}
			if referer != nil && httpguts.ValidHeaderFieldValue(referer.String()) {
				referer.Fragment, referer.RawFragment = "", ""
				headers.referer = escapeCoverHeaderMarkers(referer.String())
			}
		case "user-agent":
			headers.userAgent = value
		case "cookie":
			headers.cookie = value
		case "origin":
			headers.origin = value
		}
	}
	if len(matches) > 0 {
		raw = raw[:matches[0][0]]
	}
	return nativeCoverURL(raw), headers
}

func escapeCoverHeaderMarkers(value string) string {
	return coverHeaderSuffix.ReplaceAllString(value, "%40${1}=")
}

func preserveNativeCoverHeaders(previous, fresh string) string {
	if previous != fresh && coverHeaderSuffix.MatchString(previous) && !coverHeaderSuffix.MatchString(fresh) {
		previousURL, headers := parseNativeCoverAddress(previous)
		freshURL, _ := parseNativeCoverAddress(fresh)
		if headers != (coverRequestHeaders{}) && sameNativeCoverAddress(previousURL, freshURL) {
			return previous
		}
	}
	return fresh
}

func sameNativeCoverAddress(a, b *url.URL) bool {
	return a != nil && b != nil && a.String() == b.String()
}

func sameCoverOrigin(a, b *url.URL) bool {
	if a.Scheme != b.Scheme || !strings.EqualFold(a.Hostname(), b.Hostname()) {
		return false
	}
	defaultPort := "80"
	if a.Scheme == "https" {
		defaultPort = "443"
	}
	return FirstNonEmpty(a.Port(), defaultPort) == FirstNonEmpty(b.Port(), defaultPort)
}

func nativeCoverURL(raw string) *url.URL {
	address := strings.TrimSpace(html.UnescapeString(strings.TrimSpace(raw)))
	if address == "" {
		return nil
	}
	address = strings.ReplaceAll(address, `\/`, "/")
	if strings.HasPrefix(address, "//") {
		address = "https:" + address
	}
	parsed, err := url.Parse(address)
	if err != nil || !ValidNativeCoverURL(parsed) {
		return nil
	}
	return parsed
}
