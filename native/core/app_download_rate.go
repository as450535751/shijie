package core

import (
	"context"
	"sync"
	"time"
)

type downloadRateLimiter struct {
	mu    sync.Mutex
	limit int64
	next  time.Time
}

func (limiter *downloadRateLimiter) set(megabytes int) {
	limiter.mu.Lock()
	if megabytes <= 0 {
		limiter.limit = 0
	} else {
		limiter.limit = int64(megabytes) << 20
	}
	limiter.next = time.Time{}
	limiter.mu.Unlock()
}

func (limiter *downloadRateLimiter) wait(ctx context.Context, bytes int) error {
	if limiter == nil || bytes <= 0 {
		return nil
	}
	limiter.mu.Lock()
	limit := limiter.limit
	if limit <= 0 {
		limiter.mu.Unlock()
		return nil
	}
	now := time.Now()
	start := limiter.next
	if start.Before(now) {
		start = now
	}
	limiter.next = start.Add(time.Duration(float64(bytes) / float64(limit) * float64(time.Second)))
	limiter.mu.Unlock()
	delay := time.Until(start)
	if delay <= 0 {
		return nil
	}
	timer := time.NewTimer(delay)
	defer timer.Stop()
	select {
	case <-ctx.Done():
		return ctx.Err()
	case <-timer.C:
		return nil
	}
}
