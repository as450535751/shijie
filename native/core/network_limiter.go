package core

import (
	"context"
	"fmt"
	"io"
	"net/http"
	"strings"
	"sync"
	"time"
)

type requestGate struct {
	foreground     bool
	background     bool
	backgroundRead bool
	lastStart      time.Time
}

type RequestBackoff struct {
	host   string
	until  time.Time
	status int
	reason string
	code   string
	origin string
}

func (backoff *RequestBackoff) Unwrap() error {
	return sourceResponseError{code: backoff.code, host: backoff.host, origin: backoff.origin, status: backoff.status, reason: backoff.reason}
}

func (backoff *RequestBackoff) Error() string {
	reason := ""
	if backoff.reason != "" {
		reason = "：" + backoff.reason
	}
	seconds := max(1, int(time.Until(backoff.until).Seconds()+0.999))

	if backoff.code == sourceChallengeCode {
		// 人机验证不会因为等待而通过，不要给出「秒后重试」的误导提示。
		return fmt.Sprintf("%s HTTP %d%s", backoff.host, backoff.status, reason)
	}
	return fmt.Sprintf("%s HTTP %d%s，请在 %d 秒后重试", backoff.host, backoff.status, reason, seconds)
}

func catalogResponseBlockReason(response *http.Response, body []byte) string {
	failure := inspectSourceResponse(response, body)
	if failure.blocked() {
		return failure.reason
	}
	return ""
}

func (d *Downloader) catalogResponseError(request *http.Request, response *http.Response, body []byte) error {
	failure := inspectSourceResponse(response, body)
	if failure.host == "" {
		failure.host = strings.ToLower(request.URL.Hostname())
	}
	if d.limiter == nil || failure.code == "" {
		return failure
	}
	if failure.blocked() && !strings.EqualFold(strings.TrimSpace(response.Header.Get("Cf-Mitigated")), "challenge") {
		d.limiter.observeBlock(request, response, failure)
	}
	background := backgroundRequest(request.Context())
	if failure.code == sourceChallengeCode && !background {
		return failure
	}
	d.limiter.mu.Lock()
	defer d.limiter.mu.Unlock()
	backoffs := d.limiter.backoffs
	if background && failure.code != sourceRateLimitCode {
		backoffs = d.limiter.backgroundBackoffs
	}
	host := strings.ToLower(request.URL.Hostname())
	if previous := backoffs[host]; previous != nil && previous.status == failure.status && previous.code == failure.code && time.Now().Before(previous.until) {
		return previous
	}
	return failure
}

type requestLimiter struct {
	concurrency              int
	active                   int
	parallelBackgroundActive int
	foregroundWaiting        int
	lastForeground           time.Time
	interval                 time.Duration
	mu                       sync.Mutex
	gates                    map[string]*requestGate
	backoffs                 map[string]*RequestBackoff
	backgroundBackoffs       map[string]*RequestBackoff
	forbiddenStreaks         map[string]int
	changed                  chan struct{}
}

const forbiddenStreakLimit = 3

type BackgroundCatalogKey struct{}

type lowPriorityRequestKey struct{}

func backgroundRequest(ctx context.Context) bool {
	catalog, _ := ctx.Value(BackgroundCatalogKey{}).(bool)
	lowPriority, _ := ctx.Value(lowPriorityRequestKey{}).(bool)
	return catalog || lowPriority
}

type requestLaneKey struct{}

func newRequestLimiter(concurrency int, interval time.Duration) *requestLimiter {
	if concurrency < 1 {
		concurrency = 1
	}
	return &requestLimiter{concurrency: concurrency, interval: interval, gates: map[string]*requestGate{}, backoffs: map[string]*RequestBackoff{}, backgroundBackoffs: map[string]*RequestBackoff{}, forbiddenStreaks: map[string]int{}, changed: make(chan struct{})}
}

func (limiter *requestLimiter) notifyLocked() {
	close(limiter.changed)
	limiter.changed = make(chan struct{})
}

func (limiter *requestLimiter) clearBackoffs() {
	limiter.mu.Lock()
	limiter.backoffs = map[string]*RequestBackoff{}
	limiter.backgroundBackoffs = map[string]*RequestBackoff{}
	limiter.forbiddenStreaks = map[string]int{}
	limiter.notifyLocked()
	limiter.mu.Unlock()
}

func (limiter *requestLimiter) acquire(ctx context.Context, request *http.Request) (func(), error) {
	return limiter.acquireSlot(ctx, request, canRetryWithoutBody(request), nil)
}

func (limiter *requestLimiter) acquireSlot(ctx context.Context, request *http.Request, readOnly bool, ticket *reservation) (func(), error) {
	background := backgroundRequest(ctx)
	parallelBackground, _ := ctx.Value(lowPriorityRequestKey{}).(bool)
	host := strings.ToLower(request.URL.Hostname())
	source := ProviderSourceForURL(request.URL.String())
	if source == "" {
		source = host
		if strings.HasSuffix(host, ".cloudfront.net") {
			source = "cloudfront"
		}
	}
	if lane, _ := ctx.Value(requestLaneKey{}).(string); lane != "" {
		source += "#" + lane
	}
	limiter.mu.Lock()
	if !background {
		limiter.foregroundWaiting++
		defer func() {
			limiter.mu.Lock()
			limiter.foregroundWaiting--
			limiter.notifyLocked()
			limiter.mu.Unlock()
		}()
	}
	gate := limiter.gates[source]
	if gate == nil {
		gate = &requestGate{}
		limiter.gates[source] = gate
	}
	limiter.mu.Unlock()
	for {
		if err := ctx.Err(); err != nil {
			return nil, err
		}
		limiter.mu.Lock()
		if backoff := limiter.backoffs[host]; backoff != nil && time.Now().Before(backoff.until) {
			limiter.mu.Unlock()
			return nil, backoff
		}
		if backoff := limiter.backgroundBackoffs[host]; background && backoff != nil && time.Now().Before(backoff.until) {
			limiter.mu.Unlock()
			return nil, backoff
		}
		delay := time.Until(gate.lastStart.Add(limiter.interval))
		if background {
			if idleDelay := time.Until(limiter.lastForeground.Add(limiter.interval)); idleDelay > delay {
				delay = idleDelay
			}
		}
		backgroundCapacity := limiter.active == 0
		if parallelBackground && limiter.active == limiter.parallelBackgroundActive {
			backgroundCapacity = limiter.active < min(2, max(1, limiter.concurrency-1))
		}
		lowPriorityReady := !background || limiter.foregroundWaiting == 0 && backgroundCapacity
		siteReady := !gate.foreground && (!gate.background || !background && readOnly && gate.backgroundRead)
		if lowPriorityReady && siteReady && limiter.active < limiter.concurrency && delay <= 0 {
			if background {
				gate.background, gate.backgroundRead = true, readOnly
				if ticket != nil && !readOnly {
					ticket.backgroundGate = gate
				}
			} else {
				gate.foreground = true
			}
			gate.lastStart = time.Now()
			limiter.active++
			if parallelBackground {
				limiter.parallelBackgroundActive++
			}
			limiter.mu.Unlock()
			break
		}
		changed := limiter.changed
		limiter.mu.Unlock()
		var timer *time.Timer
		var deadline <-chan time.Time
		if delay > 0 {
			timer = time.NewTimer(delay)
			deadline = timer.C
		}
		select {
		case <-changed:
		case <-deadline:
		case <-ctx.Done():
		}
		if timer != nil {
			timer.Stop()
		}
	}
	var once sync.Once
	return func() {
		once.Do(func() {
			limiter.mu.Lock()
			limiter.active--
			if parallelBackground {
				limiter.parallelBackgroundActive--
			}
			if background {
				gate.background, gate.backgroundRead = false, false
			} else {
				gate.foreground = false
				limiter.lastForeground = time.Now()
			}
			limiter.notifyLocked()
			limiter.mu.Unlock()
		})
	}, nil
}

func (limiter *requestLimiter) observe(request *http.Request, response *http.Response) {
	host := strings.ToLower(request.URL.Hostname())
	failure := inspectSourceResponse(response, nil)
	challenged := failure.code == sourceChallengeCode
	limiter.mu.Lock()
	if response.StatusCode == http.StatusForbidden && !challenged {
		limiter.forbiddenStreaks[host]++
	} else {
		delete(limiter.forbiddenStreaks, host)
	}
	repeatedlyForbidden := limiter.forbiddenStreaks[host] >= forbiddenStreakLimit
	limiter.mu.Unlock()
	if failure.code == sourceRateLimitCode || challenged || repeatedlyForbidden ||
		failure.code == sourceServerCode && retryAfter(response.Header, time.Now()) > 0 {
		limiter.observeBlock(request, response, failure)
	}
}

func (limiter *requestLimiter) observeMedia(request *http.Request, response *http.Response) {
	if response.StatusCode == http.StatusForbidden && !strings.EqualFold(response.Header.Get("Cf-Mitigated"), "challenge") {
		return
	}
	limiter.observe(request, response)
}

func (limiter *requestLimiter) observeBlock(request *http.Request, response *http.Response, failure sourceResponseError) {
	now := time.Now()
	delay := retryAfter(response.Header, now)
	if delay == 0 {
		delay = time.Minute
	}
	host := strings.ToLower(request.URL.Hostname())
	limiter.mu.Lock()
	backoffs := limiter.backoffs
	background := backgroundRequest(request.Context())
	if failure.code == sourceChallengeCode || background && failure.code != sourceRateLimitCode {
		backoffs = limiter.backgroundBackoffs
	}
	backoffs[host] = &RequestBackoff{host: host, origin: failure.origin, until: now.Add(delay), status: failure.status, reason: failure.reason, code: failure.code}
	limiter.notifyLocked()
	limiter.mu.Unlock()
}

type limitedResponseBody struct {
	io.ReadCloser
	release func()
}

func (body *limitedResponseBody) Close() error {
	err := body.ReadCloser.Close()
	body.release()
	return err
}

func (d *Downloader) doCatalogRequestWithTimeout(request *http.Request, timeout time.Duration) (*http.Response, error) {
	return d.doPreparedCatalogRequest(request, timeout, nil)
}

func (d *Downloader) doPreparedCatalogRequest(request *http.Request, timeout time.Duration, prepare func(*http.Request)) (*http.Response, error) {
	if background := backgroundRequest(request.Context()); background && (timeout <= 0 || timeout > 8*time.Second) {
		timeout = 8 * time.Second
	}
	cancel := func() {}
	if timeout > 0 {
		var ctx context.Context
		ctx, cancel = context.WithTimeout(request.Context(), timeout)
		request = request.WithContext(ctx)
	}
	release, queued, err := d.waitForRequest(request, "catalog")
	if err != nil {
		cancel()
		return nil, err
	}
	if prepare != nil {
		prepare(request)
	}
	client := moduleSessionClient(d.client, request)
	if validator := redirectValidatorFromContext(request.Context()); validator != nil {
		scoped := *client
		previousRedirect := scoped.CheckRedirect
		scoped.CheckRedirect = func(next *http.Request, via []*http.Request) error {
			stripSensitiveCrossHostHeaders(next, via)
			if err := validator(next, via); err != nil {
				return err
			}
			if previousRedirect != nil {
				return previousRedirect(next, via)
			}
			return nil
		}
		client = &scoped
	}
	response, err := d.timedRequest(client, request, "catalog", queued)
	if err != nil {
		cancel()
		release()
		return nil, classifyTransportFailure(err)
	}
	d.limiter.observe(request, response)
	response.Body = &limitedResponseBody{ReadCloser: response.Body, release: func() { cancel(); release() }}
	return response, nil
}
