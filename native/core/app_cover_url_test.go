package core

import "testing"

func TestNormalizeNativeCoverAddress(t *testing.T) {
	cases := []struct {
		name string
		raw  string
		want string
	}{
		{"entity", "https://pic.example.com/a.jpg?x=1&amp;y=2", "https://pic.example.com/a.jpg?x=1&y=2"},
		{"protocol-relative", "//pic.example.com/a.jpg", "https://pic.example.com/a.jpg"},
		{"escaped-slash", `https:\/\/pic.example.com\/a.jpg`, "https://pic.example.com/a.jpg"},
		{"empty", "   ", ""},
		{"not-url", "/static/img/placeholder.png", ""},
		{"js-scheme", "javascript:alert(1)", ""},
		{"ftp", "ftp://pic.example.com/a.jpg", ""},
	}
	for _, c := range cases {
		if got := NormalizeNativeCoverAddress(c.raw); got != c.want {
			t.Fatalf("%s: got %q want %q", c.name, got, c.want)
		}
	}
}

func TestNativeCoverAddressPreservesSupportedHeaderSuffixes(t *testing.T) {
	raw := "//pic.example.com/a@b.jpg?x=a%40b&amp;y=2" +
		"@referer=https://video.example.com/watch?x=1&amp;y=x%2Fy" +
		"@USER-AGENT=Cover Agent@test@Cookie=session=x%2Fy; other=value@Origin=https://example.com"
	cover := NativeNormalize(Drama{ID: "example:1", Cover: raw}).Cover
	address, headers := parseNativeCoverAddress(cover)
	if address == nil || address.String() != "https://pic.example.com/a@b.jpg?x=a%40b&y=2" {
		t.Fatalf("address = %v", address)
	}
	if headers != (coverRequestHeaders{
		referer: "https://video.example.com/watch?x=1&y=x%2Fy", userAgent: "Cover Agent@test",
		cookie: "session=x%2Fy; other=value", origin: "https://example.com",
	}) {
		t.Fatalf("headers = %+v", headers)
	}
	if normalized := NormalizeNativeCoverAddress(cover); normalized != cover {
		t.Fatalf("cover did not round-trip cleanly: %q -> %q", cover, normalized)
	}
	if got := NormalizeNativeCoverAddress("https://pic.example.com/a.jpg@Referer=javascript:bad@User-Agent=abc\r\nextra@Cookie=one\r\ntwo"); got != "https://pic.example.com/a.jpg" {
		t.Fatalf("invalid headers changed cover: %q", got)
	}
}

func TestNativeDetailAddsHeadersToTheSameCover(t *testing.T) {
	drama := LibraryDrama{ID: "example:1", Cover: "https://pic.example.com/a.jpg"}
	detail := NativeNormalize(Drama{ID: drama.ID, Cover: drama.Cover + "@User-Agent=CoverAgent"})
	result := mergeNativeDetailMetadata(drama, detail)
	if result.Cover != detail.Cover {
		t.Fatalf("merged cover = %q", result.Cover)
	}
}

func TestNativeCatalogRefreshPreservesHeadersForTheSameCover(t *testing.T) {
	const address = "https://pic.example.com/a.jpg?size=300"
	const current = address + "@Referer=https://video.example.com/"
	const updated = address + "@User-Agent=CoverAgent"
	const different = "https://pic.example.com/a.jpg?size=600"
	previous := LibraryDrama{ID: "example:1", Cover: current}
	for _, test := range []struct{ fresh, want string }{
		{address, current},
		{updated, updated},
		{different, different},
	} {
		fresh := LibraryDrama{ID: previous.ID, Cover: test.fresh}
		if got := MergeNativeDrama(previous, fresh).Cover; got != test.want {
			t.Errorf("catalog refresh for %q = %q, want %q", test.fresh, got, test.want)
		}
	}
}
