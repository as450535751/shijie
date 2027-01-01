package core

import (
	"context"
	"errors"
	"net"
	"net/http"
	"net/http/httptrace"
	"sync/atomic"
	"time"
)

type protocolResult struct {
	response *http.Response
	err      error
	tcp      bool
	cancel   context.CancelCauseFunc
}

type protocolRace struct {
	tcpFirst, tcpWon, quicStarted bool
}

func isQUICConnection(info httptrace.GotConnInfo) bool {
	if info.Conn == nil {
		return false
	}
	_, ok := info.Conn.RemoteAddr().(*net.UDPAddr)
	return ok
}

func (race *protocolRace) roundTrip(req *http.Request, connectLimit time.Duration, quicRequest, tcpRequest networkRoundTrip) (*http.Response, error) {
	results := make(chan *protocolResult)
	var connected atomic.Bool
	var cancelH3, cancelTCP context.CancelCauseFunc
	start := func(tcp bool, send networkRoundTrip) context.CancelCauseFunc {
		ctx, cancel := context.WithCancelCause(req.Context())
		if !tcp {
			race.quicStarted = true
			ctx = httptrace.WithClientTrace(ctx, &httptrace.ClientTrace{GotConn: func(info httptrace.GotConnInfo) {
				if isQUICConnection(info) {
					connected.Store(true)
				}
			}})
		}
		scoped := req.WithContext(ctx)
		scoped.Header = req.Header.Clone()
		go func() {
			res, err := send(scoped)
			select {
			case results <- &protocolResult{res, err, tcp, cancel}:
			case <-ctx.Done():
				if res != nil {
					_ = res.Body.Close()
				}
			}
		}()
		return cancel
	}
	started := time.Now()
	var delay <-chan time.Time
	if race.tcpFirst {
		cancelTCP = start(true, tcpRequest)
		delay = time.After(connectLimit)
	} else {
		cancelH3 = start(false, quicRequest)
		delay = time.After(min(75*time.Millisecond, connectLimit/2))
	}
	startBackup := func() {
		delay = nil
		if req.Context().Err() != nil {
			return
		}
		if cancelTCP == nil {
			cancelTCP = start(true, tcpRequest)
		} else if cancelH3 == nil {
			cancelH3 = start(false, quicRequest)
		}
	}
	var saved, winner *protocolResult
	defer func() {
		if cancelH3 != nil && (winner == nil || winner.tcp) {
			cancelH3(errRouteSuperseded)
		}
		if cancelTCP != nil && (winner == nil || !winner.tcp) {
			cancelTCP(errRouteSuperseded)
		}
		if saved != nil && saved != winner && saved.response != nil {
			_ = saved.response.Body.Close()
		}
	}()
	for winner == nil {
		select {
		case <-req.Context().Done():
			return nil, req.Context().Err()
		case <-delay:
			remaining := min(200*time.Millisecond, connectLimit) - time.Since(started)
			if connected.Load() && remaining > 0 {
				delay = time.After(remaining)
			} else {
				startBackup()
			}
		case result := <-results:
			if delay != nil && errors.Is(result.err, errNetworkChanged) {
				return nil, result.err
			}
			if result.err == nil && !retryableGateway(result.response) {
				winner = result
			} else if saved != nil {
				if saved.response != nil || result.response == nil && saved.tcp {
					winner = saved
					if result.response != nil {
						_ = result.response.Body.Close()
					}
				} else {
					winner = result
				}
			} else {
				saved = result
				startBackup()
			}
		}
	}
	if err := req.Context().Err(); err != nil {
		if winner.response != nil {
			_ = winner.response.Body.Close()
		}
		if saved == winner {
			saved = nil
		}
		winner = nil
		return nil, err
	}
	if winner.err != nil {
		winner.cancel(winner.err)
		return nil, winner.err
	}
	race.tcpWon = winner.tcp
	winner.response.Request = req
	winner.response.Body = networkResponseBody{winner.response.Body, func() { winner.cancel(nil) }}
	return winner.response, nil
}
