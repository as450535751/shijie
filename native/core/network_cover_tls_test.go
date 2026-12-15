package core

import (
	"crypto/tls"
	"errors"
	"testing"
)

func TestIsCoverCertificateFailure(t *testing.T) {
	cases := []struct {
		name string
		err  error
		want bool
	}{
		{"nil", nil, false},
		{"plain", errors.New("connection refused"), false},
		{"timeout", errors.New("context deadline exceeded"), false},
		{"cert-wrap", &tls.CertificateVerificationError{Err: errors.New("x509: certificate has expired")}, true},
		{"x509-text", errors.New("tls: failed to verify certificate: x509: certificate signed by unknown authority"), true},
	}
	for _, c := range cases {
		if got := isCoverCertificateFailure(c.err); got != c.want {
			t.Fatalf("%s: got %v want %v", c.name, got, c.want)
		}
	}
}

func TestCoverLenientTLSConfigRejectsHostnameMismatch(t *testing.T) {
	config := coverLenientTLSConfig()
	if config == nil || config.VerifyConnection == nil {
		t.Fatal("宽松校验缺少 VerifyConnection")
	}
	err := config.VerifyConnection(tls.ConnectionState{})
	if err == nil {
		t.Fatal("空连接状态应被拒绝")
	}
}
