package core

import (
	"bytes"
	"context"
	"crypto/tls"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"runtime"
	"strconv"
	"strings"
	"syscall"
	"time"
)

const (
	sourceChallengeCode = "source_challenge"
	sourceForbiddenCode = "source_forbidden"
	sourceRateLimitCode = "source_rate_limited"
	sourceServerCode    = "source_server_error"
	sourceResetCode     = "source_connection_reset"
)

type sourceNetworkError struct {
	code    string
	message string
	cause   error
}

func (failure sourceNetworkError) Error() string { return failure.message }
func (failure sourceNetworkError) Unwrap() error { return failure.cause }

func classifyTransportFailure(err error) error {
	var dns *net.DNSError
	var dial *net.OpError
	var certificate *tls.CertificateVerificationError
	var alert tls.AlertError
	var record tls.RecordHeaderError
	var timedOut net.Error
	const winsockConnectionReset = syscall.Errno(10054)
	code, message := "source_request_failed", Truncate(err.Error(), 200)
	switch {
	case errors.Is(err, context.Canceled):
		code, message = "source_canceled", "请求已取消"
	case errors.As(err, &dns):
		code, message = "source_dns_error", "域名解析失败"
	case errors.As(err, &dial) && strings.HasPrefix(dial.Net, "tcp") &&
		(errors.Is(dial, syscall.ECONNRESET) || runtime.GOOS == "windows" && errors.Is(dial, winsockConnectionReset)):
		code, message = sourceResetCode, "TCP 连接被重置（ECONNRESET）"
	case errors.Is(err, context.DeadlineExceeded), errors.As(err, &timedOut) && timedOut.Timeout():
		code, message = "source_timeout", "请求超时"
	case errors.As(err, &certificate):
		code, message = "source_tls_certificate", "TLS 证书验证失败"
	case errors.As(err, &alert), errors.As(err, &record):
		code, message = "source_tls_error", "TLS 握手失败"
	case errors.As(err, &dial) && dial.Op == "dial":
		code, message = "source_connect_error", "建立连接失败"
	case errors.Is(err, io.EOF), errors.Is(err, io.ErrUnexpectedEOF), errors.Is(err, net.ErrClosed), errors.Is(err, syscall.EPIPE):
		code, message = "source_connection_closed", "连接提前关闭"
	}
	return sourceNetworkError{code: code, message: message, cause: err}
}

type sourceResponseError struct {
	code   string
	host   string
	origin string
	status int
	reason string
}

func (failure sourceResponseError) Error() string {
	message := fmt.Sprintf("%s HTTP %d", failure.host, failure.status)
	if failure.reason != "" {
		message += "：" + failure.reason
	}
	return message
}

func (failure sourceResponseError) blocked() bool {
	return failure.code == sourceChallengeCode || failure.reason == "站点已明确限制当前请求"
}

func sourceErrorCode(err error) string {
	var network sourceNetworkError
	if errors.As(err, &network) {
		return network.code
	}
	var failure sourceResponseError
	if errors.As(err, &failure) {
		return failure.code
	}
	var backoff *RequestBackoff
	if errors.As(err, &backoff) {
		return backoff.code
	}
	return ""
}

func readSourceResponse(response *http.Response, limit int64) (HTTPResponse, sourceResponseError, error) {
	data, readErr := io.ReadAll(io.LimitReader(response.Body, limit+1))
	failure := inspectSourceResponse(response, data)
	result := HTTPResponse{
		Status: response.StatusCode, Code: failure.code, Header: response.Header.Clone(),
		Protocol: response.Proto, Blocked: failure.blocked(), Oversized: int64(len(data)) > limit,
	}
	if readErr != nil {
		return result, failure, sourceNetworkError{code: "source_body_read", message: "读取 HTTP 响应体失败", cause: readErr}
	}
	if result.Oversized {
		return result, failure, sourceNetworkError{code: "source_body_too_large", message: "HTTP 响应体超过大小限制"}
	}
	result.Body = data
	return result, failure, nil
}

func inspectSourceResponse(response *http.Response, body []byte) sourceResponseError {
	failure := sourceResponseError{status: response.StatusCode}
	if response.Request != nil && response.Request.URL != nil {
		failure.host = strings.ToLower(response.Request.URL.Hostname())
		failure.origin = ProviderMediaOrigin(response.Request.URL)
	}
	page := strings.ToLower(string(bytes.TrimSpace(body[:min(len(body), 64<<10)])))
	isPage := strings.HasPrefix(page, "<") || strings.HasPrefix(page, "\ufeff<")
	switch {
	case strings.EqualFold(strings.TrimSpace(response.Header.Get("Cf-Mitigated")), "challenge"),
		isPage && (strings.Contains(page, "_cf_chl_opt") || strings.Contains(page, "<title>just a moment") && strings.Contains(page, "cloudflare")):
		failure.code, failure.reason = sourceChallengeCode, "站点要求完成人机验证"
	case isPage && strings.Contains(page, "cloudflare") && (strings.Contains(page, "sorry, you have been blocked") || strings.Contains(page, "you are unable to access")):
		failure.code, failure.reason = sourceForbiddenCode, "站点已明确限制当前请求"
	case response.StatusCode == http.StatusUnauthorized:
		failure.code, failure.reason = "source_unauthenticated", "站点要求登录"
	case response.StatusCode == http.StatusForbidden:
		failure.code, failure.reason = sourceForbiddenCode, "站点限制了当前请求"
	case response.StatusCode == http.StatusTooManyRequests:
		failure.code, failure.reason = sourceRateLimitCode, "站点请求频率受限"
	case response.StatusCode >= 500 && response.StatusCode <= 599:
		failure.code, failure.reason = sourceServerCode, "站点服务异常"
	}
	return failure
}

func retryAfter(header http.Header, now time.Time) time.Duration {
	const limit = 30 * time.Minute
	value := strings.TrimSpace(header.Get("Retry-After"))
	if seconds, err := strconv.ParseInt(value, 10, 64); err == nil && seconds > 0 {
		return time.Duration(min(seconds, int64(limit/time.Second))) * time.Second
	}
	if until, err := http.ParseTime(value); err == nil && until.After(now) {
		return min(until.Sub(now), limit)
	}
	return 0
}
