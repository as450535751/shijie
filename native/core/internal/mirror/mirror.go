package mirror

import (
	"context"
	"crypto/tls"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/url"
	"regexp"
	"strings"
	"syscall"
	"time"
)

const AttemptTimeout = 6 * time.Second

func Attempt(ctx context.Context, index, count int) (context.Context, context.CancelFunc) {
	if count <= 1 {
		return context.WithCancel(ctx)
	}
	timeout := AttemptTimeout
	if deadline, ok := ctx.Deadline(); ok {
		timeout = min(timeout, time.Until(deadline)/time.Duration(count-index+1))
	}
	return context.WithTimeout(ctx, timeout)
}

var pathPart = regexp.MustCompile(`^[A-Za-z0-9_.-]+$`)

func GitHubFile(address string) (repo, ref, file string, ok bool) {
	u, err := url.Parse(address)
	if err != nil || u.Scheme != "https" || u.User != nil || strings.ContainsAny(address, "?#%") {
		return "", "", "", false
	}
	parts := strings.Split(strings.TrimPrefix(u.Path, "/"), "/")
	if len(parts) < 4 {
		return "", "", "", false
	}
	for _, part := range parts {
		if part == "." || part == ".." || !pathPart.MatchString(part) {
			return "", "", "", false
		}
	}
	rest := parts[2:]
	switch strings.ToLower(u.Host) {
	case "raw.githubusercontent.com":
	case "github.com":
		if rest[0] != "raw" {
			return "", "", "", false
		}
		rest = rest[1:]
	default:
		return "", "", "", false
	}
	if len(rest) >= 4 && rest[0] == "refs" && (rest[1] == "heads" || rest[1] == "tags") {
		rest = rest[2:]
	}
	if len(rest) < 2 {
		return "", "", "", false
	}
	return parts[0] + "/" + parts[1], rest[0], strings.Join(rest[1:], "/"), true
}

type statusError struct {
	code  int
	retry bool
}

func (e statusError) Error() string { return fmt.Sprintf("HTTP %d", e.code) }

func StatusError(response *http.Response) error {
	e := statusError{code: response.StatusCode}
	switch e.code {
	case 408, 500, 502, 503, 504:
		e.retry = response.Header.Get("Retry-After") == "" &&
			!strings.EqualFold(response.Header.Get("Cf-Mitigated"), "challenge")
	}
	return e
}

func NotFound(err error) bool {
	var status statusError
	return errors.As(err, &status) && status.code == http.StatusNotFound
}

func Retryable(err error) bool {
	var status statusError
	if errors.As(err, &status) {
		return status.retry
	}
	var cert *tls.CertificateVerificationError
	if errors.Is(err, context.Canceled) || errors.As(err, &cert) {
		return false
	}
	var network net.Error
	var dns *net.DNSError
	var op *net.OpError
	return errors.As(err, &network) && network.Timeout() || errors.As(err, &dns) ||
		errors.As(err, &op) && (op.Op == "dial" || op.Op == "read" || op.Op == "write") ||
		errors.Is(err, syscall.ECONNRESET) || errors.Is(err, syscall.ECONNREFUSED) ||
		errors.Is(err, io.EOF) || errors.Is(err, io.ErrUnexpectedEOF) || errors.Is(err, net.ErrClosed)
}

func Message(err error) string {
	var network net.Error
	var cert *tls.CertificateVerificationError
	var status statusError
	switch {
	case errors.As(err, &status):
		return status.Error()
	case errors.As(err, &cert):
		return "TLS 证书验证失败"
	case errors.As(err, &network) && network.Timeout():
		return "请求超时"
	case errors.As(err, &network) || Retryable(err):
		return "网络连接失败"
	default:
		return err.Error()
	}
}
