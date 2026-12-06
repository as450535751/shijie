package core

import (
	"context"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

type renderFixtureTransport func(*http.Request) *http.Response

func (transport renderFixtureTransport) RoundTrip(r *http.Request) (*http.Response, error) {
	response := transport(r)
	response.Request = r
	return response, nil
}

func renderFixtureResponse(status int, contentType, body string) *http.Response {
	return &http.Response{StatusCode: status, Header: http.Header{"Content-Type": {contentType}}, Body: io.NopCloser(strings.NewReader(body))}
}

func TestRenderResourcesAuthorizationAndIsolation(t *testing.T) {
	requests := 0
	client := &http.Client{
		CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
		Transport: renderFixtureTransport(func(r *http.Request) *http.Response {
			requests++
			if r.Header.Get("Cookie") != "" || r.Header.Get("Authorization") != "" {
				t.Error("site received session credentials")
			}
			switch r.URL.Path {
			case "/start":
				redirect := renderFixtureResponse(http.StatusFound, "text/html", "")
				redirect.Header.Set("Location", "/page")
				return redirect
			case "/page":
				page := renderFixtureResponse(http.StatusOK, "text/html", "<main>fixture</main>")
				page.Header.Set("Set-Cookie", "session=private")
				page.Header.Set("Content-Security-Policy", "object-src 'none'")
				return page
			case "/script.js":
				return renderFixtureResponse(http.StatusOK, "application/javascript", "document.title = 'fixture';")
			default:
				t.Fatalf("unexpected outbound request %s", r.URL)
				return nil
			}
		}),
	}
	hosts := []string{"fixture.example", "*.fixture.example"}
	session := &renderResourceSession{module: &jsModule{manifest: ModuleManifest{Hosts: hosts}}, client: client, token: "fixture-token"}
	input := renderBridgeRequest{jsRenderRequest: jsRenderRequest{URL: "https://fixture.example/start#tab"}, Hosts: hosts}
	if err := session.loadDocument(context.Background(), &input); err != nil || input.URL != "https://fixture.example/page#tab" {
		t.Fatalf("document = %q, error = %v", input.URL, err)
	}
	serve := func(token string, resource renderResource) *httptest.ResponseRecorder {
		encoded, err := json.Marshal(resource)
		if err != nil {
			t.Fatal(err)
		}
		r := httptest.NewRequest(http.MethodPost, "/resource", strings.NewReader(string(encoded)))
		r.Header.Set("Authorization", "Bearer "+token)
		w := httptest.NewRecorder()
		session.serve(w, r)
		return w
	}
	document := serve(session.token, renderResource{URL: "https://fixture.example/page", Method: http.MethodGet, Document: true})
	if document.Code != http.StatusOK || document.Body.String() != "<main>fixture</main>" || document.Header().Get("Set-Cookie") != "" ||
		len(document.Header().Values("Content-Security-Policy")) != 2 {
		t.Fatalf("unexpected isolated document: %d %v %q", document.Code, document.Header(), document.Body)
	}
	asset := renderResource{URL: "https://assets.fixture.example/script.js", Method: http.MethodGet, Headers: map[string]string{"Cookie": "secret", "Authorization": "secret"}}
	if got := serve("wrong-token", asset); got.Code != http.StatusForbidden {
		t.Fatalf("uncredentialed request returned %d", got.Code)
	}
	if got := serve(session.token, asset); got.Code != http.StatusOK {
		t.Fatalf("approved asset returned %d", got.Code)
	}
	asset.Method = http.MethodPost
	if got := serve(session.token, asset); got.Code != http.StatusForbidden {
		t.Fatalf("write request returned %d", got.Code)
	}
	for _, address := range []string{"https://other.example/script.js", "http://fixture.example/script.js", "https://fixture.example:444/script.js"} {
		asset.URL, asset.Method = address, http.MethodGet
		if got := serve(session.token, asset); got.Code != http.StatusForbidden {
			t.Errorf("non-authorized URL %s returned %d", address, got.Code)
		}
	}
	if requests != 3 {
		t.Fatalf("outbound request count = %d, want 3", requests)
	}
}

func TestRenderResourcesRejectChallengeDocument(t *testing.T) {
	client := &http.Client{Transport: renderFixtureTransport(func(r *http.Request) *http.Response {
		response := renderFixtureResponse(http.StatusForbidden, "text/html", "<script>challenge fixture</script>")
		response.Header.Set("Cf-Mitigated", "challenge")
		return response
	})}
	hosts := []string{"fixture.example"}
	s := &renderResourceSession{module: &jsModule{manifest: ModuleManifest{Hosts: hosts}}, client: client}
	input := renderBridgeRequest{jsRenderRequest: jsRenderRequest{URL: "https://fixture.example/"}, Hosts: hosts}
	if err := s.loadDocument(context.Background(), &input); sourceErrorCode(err) != sourceChallengeCode || len(s.document) != 0 {
		t.Fatalf("challenge code = %q, document length = %d", sourceErrorCode(err), len(s.document))
	}
}
