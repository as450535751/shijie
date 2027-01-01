package core

import (
	"context"
	"errors"
	"slices"
	"strings"
	"time"
)

const (
	nativeReadLimit        = 16
	nativeReadQueueLimit   = 32
	nativeReadSessionLimit = 128
)

var errNativeReadBusy = errors.New("正在处理的请求较多，请稍后重试")

type nativeReadRequest struct {
	sequence int64
	cancel   context.CancelFunc
	updated  time.Time
	ready    chan struct{}
	running  bool
}

func validNativeRead(input nativeInput) bool {
	return input.Sequence > 0 && len(input.Session) > 0 && len(input.Session) <= 128 &&
		strings.IndexFunc(input.Session, func(r rune) bool {
			return !(r >= '0' && r <= '9' || r >= 'a' && r <= 'z' || r >= 'A' && r <= 'Z' || strings.ContainsRune("-_:.", r))
		}) < 0
}

func (engine *nativeEngine) beginRead(ctx context.Context, input nativeInput) (context.Context, func(), error) {
	if !validNativeRead(input) {
		return nil, nil, errors.New("请求标记无效")
	}
	work, request, err := engine.scheduleRead(ctx, input)
	if err != nil {
		return nil, nil, err
	}
	finish := func() { engine.finishRead(input.Session, request) }
	if request.ready != nil {
		select {
		case <-request.ready:
		case <-work.Done():
		}
	}
	if err := work.Err(); err != nil {
		finish()
		return nil, nil, err
	}
	return work, finish, nil
}

func (engine *nativeEngine) scheduleRead(ctx context.Context, input nativeInput) (context.Context, *nativeReadRequest, error) {
	engine.readMu.Lock()
	defer engine.readMu.Unlock()
	engine.prepareReadsLocked()
	previous := engine.reads[input.Session]
	if previous != nil && input.Sequence <= previous.sequence {
		return nil, nil, context.Canceled
	}
	if err := ctx.Err(); err != nil {
		return nil, nil, err
	}
	if previous == nil && len(engine.reads) >= nativeReadSessionLimit {
		return nil, nil, errNativeReadBusy
	}
	engine.cancelReadLocked(previous)
	request := &nativeReadRequest{sequence: input.Sequence, updated: time.Now()}
	if len(engine.readQueue) >= nativeReadQueueLimit {
		if previous != nil {
			engine.reads[input.Session] = request
		}
		return nil, nil, errNativeReadBusy
	}

	work, cancel := context.WithCancel(ctx)
	request.cancel = cancel
	engine.reads[input.Session] = request
	if engine.readCount < nativeReadLimit {
		request.running = true
		engine.readCount++
	} else {
		request.ready = make(chan struct{})
		engine.readQueue = append(engine.readQueue, request)
	}
	return work, request, nil
}

func (engine *nativeEngine) finishRead(session string, request *nativeReadRequest) {
	engine.readMu.Lock()
	defer engine.readMu.Unlock()
	engine.cancelReadLocked(request)
	if request.running {
		request.running = false
		if len(engine.readQueue) == 0 {
			engine.readCount--
		} else {
			next := engine.readQueue[0]
			engine.readQueue = slices.Delete(engine.readQueue, 0, 1)
			next.running = true
			close(next.ready)
		}
	}
	if engine.reads[session] == request {
		request.cancel, request.updated = nil, time.Now()
	}
}

func (engine *nativeEngine) cancelReadLocked(request *nativeReadRequest) {
	if request == nil || request.cancel == nil {
		return
	}
	request.cancel()
	if !request.running {
		engine.readQueue = slices.DeleteFunc(engine.readQueue, func(waiting *nativeReadRequest) bool {
			return waiting == request
		})
	}
}

func (engine *nativeEngine) prepareReadsLocked() {
	if engine.reads == nil {
		engine.reads = map[string]*nativeReadRequest{}
	}
	for key, request := range engine.reads {
		if request.cancel == nil && time.Since(request.updated) > 15*time.Minute {
			delete(engine.reads, key)
		}
	}
}

func (engine *nativeEngine) cancelRead(input nativeInput) {
	if !validNativeRead(input) {
		return
	}
	engine.readMu.Lock()
	defer engine.readMu.Unlock()
	engine.prepareReadsLocked()
	previous := engine.reads[input.Session]
	if previous != nil && input.Sequence < previous.sequence {
		return
	}
	engine.cancelReadLocked(previous)
	if len(engine.reads) < nativeReadSessionLimit || previous != nil {
		engine.reads[input.Session] = &nativeReadRequest{sequence: input.Sequence, updated: time.Now()}
	}
}
