package core

import (
	"net/http"
	"sync"
	"time"

	"github.com/quic-go/quic-go"
	"github.com/quic-go/quic-go/http3"
)

// http3FallbackTransport 先试 HTTP/3（QUIC），失败回退 TCP。
// QUIC 握手超时设得很短（3 秒），对不支持 QUIC 的主机只损失一次快速探测，
// 之后该主机会被记住，直接走 TCP，不再反复探测。
type http3FallbackTransport struct {
	quic   *http3.Transport
	tcp    http.RoundTripper
	mu     sync.Mutex
	failed map[string]bool
}

func newHTTP3Fallback(tcp http.RoundTripper) http.RoundTripper {
	return &http3FallbackTransport{
		quic: &http3.Transport{
			QUICConfig: &quic.Config{
				HandshakeIdleTimeout: 3 * time.Second,
				MaxIdleTimeout:       10 * time.Second,
			},
		},
		tcp:    tcp,
		failed: map[string]bool{},
	}
}

func (transport *http3FallbackTransport) RoundTrip(request *http.Request) (*http.Response, error) {
	host := request.URL.Hostname()
	if request.URL.Scheme != "https" {
		return transport.tcp.RoundTrip(request)
	}
	transport.mu.Lock()
	failed := transport.failed[host]
	transport.mu.Unlock()
	if failed {
		return transport.tcp.RoundTrip(request)
	}
	response, err := transport.quic.RoundTrip(request)
	if err == nil {
		return response, nil
	}
	transport.mu.Lock()
	transport.failed[host] = true
	transport.mu.Unlock()
	return transport.retryTCP(request)
}

func (transport *http3FallbackTransport) retryTCP(request *http.Request) (*http.Response, error) {
	clone := request.Clone(request.Context())
	if request.GetBody != nil {
		if body, err := request.GetBody(); err == nil {
			clone.Body = body
		}
	} else if request.Body != nil {
		clone.Body = http.NoBody
	}
	return transport.tcp.RoundTrip(clone)
}
