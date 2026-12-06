package core

import (
	"crypto/tls"
	"crypto/x509"
	"embed"
	"sync"
)

// 部分设备系统根库缺少较新的 ISRG 根与中间证书，补齐后仍按完整链校验。
//
//go:embed certs/*.pem
var supplementalRoots embed.FS

var (
	trustOnce sync.Once
	trustPool *x509.CertPool
)

func trustedRootCAs() *x509.CertPool {
	trustOnce.Do(func() {
		pool, err := x509.SystemCertPool()
		if err != nil || pool == nil {
			pool = x509.NewCertPool()
		}
		entries, err := supplementalRoots.ReadDir("certs")
		if err == nil {
			for _, entry := range entries {
				if entry.IsDir() {
					continue
				}
				data, readErr := supplementalRoots.ReadFile("certs/" + entry.Name())
				if readErr != nil {
					continue
				}
				pool.AppendCertsFromPEM(data)
			}
		}
		trustPool = pool
	})
	return trustPool
}

func baseTLSConfig() *tls.Config {
	return &tls.Config{MinVersion: tls.VersionTLS12, RootCAs: trustedRootCAs()}
}
