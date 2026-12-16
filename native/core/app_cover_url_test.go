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
