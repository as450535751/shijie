package core

import (
	"html"
	"net/url"
	"strings"
)

func NormalizeNativeCoverAddress(raw string) string {
	address := strings.TrimSpace(html.UnescapeString(strings.TrimSpace(raw)))
	if address == "" {
		return ""
	}
	address = strings.ReplaceAll(address, `\/`, "/")
	if strings.HasPrefix(address, "//") {
		address = "https:" + address
	}
	parsed, err := url.Parse(address)
	if err != nil || !ValidNativeCoverURL(parsed) {
		return ""
	}
	return parsed.String()
}
