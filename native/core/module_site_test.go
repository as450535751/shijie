package core

import "testing"

func TestProviderBaseURLFollowsGrantedSite(t *testing.T) {
	adult := false
	module := &jsModule{manifest: ModuleManifest{
		ID: "rotated", BaseURL: "https://seed.example.com", HostRotation: true,
		Adult: &adult, Hosts: []string{"*.example.com", "*.example.net"},
	}}
	provider := module.provider(&Downloader{providerHosts: map[string]string{}})
	Register(module.descriptor(), func(Host) Provider { return provider })
	t.Cleanup(func() { Unregister("rotated") })

	site := "https://live.example.net"
	provider.(*jsProvider).site.Store(&site)

	d := &Downloader{providerHosts: map[string]string{}, providers: map[string]Provider{"rotated": provider}}
	if got := d.providerBaseURL("rotated"); got != site {
		t.Fatalf("providerBaseURL = %q, want granted site %q", got, site)
	}
	if got := nativeCoverReferer(d, "rotated", "https://cdn.example.net/a.jpg"); got != site+"/" {
		t.Fatalf("cover referer = %q, want %q", got, site+"/")
	}
}

func TestProviderBaseURLFallsBackToManifest(t *testing.T) {
	adult := false
	module := &jsModule{manifest: ModuleManifest{
		ID: "plain", BaseURL: "https://seed.example.com", Adult: &adult,
		Hosts: []string{"*.example.com"},
	}}
	provider := module.provider(&Downloader{providerHosts: map[string]string{}})
	Register(module.descriptor(), func(Host) Provider { return provider })
	t.Cleanup(func() { Unregister("plain") })

	d := &Downloader{providerHosts: map[string]string{}, providers: map[string]Provider{"plain": provider}}
	if got := d.providerBaseURL("plain"); got != "https://seed.example.com" {
		t.Fatalf("providerBaseURL = %q, want manifest baseUrl", got)
	}
}
