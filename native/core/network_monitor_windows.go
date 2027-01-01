package core

import (
	"fmt"
	"syscall"
	"time"
	"unsafe"

	"golang.org/x/sys/windows"
)

const (
	windowsNetworkQuietPeriod = 350 * time.Millisecond
	windowsNetworkMaxDelay    = 2 * time.Second
)

type windowsIPForwardRowHeader struct {
	interfaceLUID  uint64
	interfaceIndex uint32
	prefix         windows.RawSockaddrInet
	prefixLength   uint8
}

func startPlatformNetworkMonitor(downloader *Downloader) {
	go func() {
		changes := make(chan struct{}, 1)
		signal := func() {
			select {
			case changes <- struct{}{}:
			default:
			}
		}
		interfaceChanged := windows.NewCallback(func(_, _ unsafe.Pointer, _ uint32) uintptr {
			signal()
			return 0
		})
		routeChanged := windows.NewCallback(func(_ unsafe.Pointer, route *windowsIPForwardRowHeader, _ uint32) uintptr {
			if route != nil && route.prefixLength == 0 {
				signal()
			}
			return 0
		})

		ipHelper := windows.NewLazySystemDLL("iphlpapi.dll")
		subscriptions := []struct {
			name     string
			callback uintptr
		}{
			{"NotifyIpInterfaceChange", interfaceChanged},
			{"NotifyUnicastIpAddressChange", interfaceChanged},
			{"NotifyRouteChange2", routeChanged},
		}
		watching := false
		for _, subscription := range subscriptions {
			proc := ipHelper.NewProc(subscription.name)
			err := proc.Find()
			if err == nil {
				var handle windows.Handle
				code, _, _ := proc.Call(windows.AF_UNSPEC, subscription.callback, 0, 0, uintptr(unsafe.Pointer(&handle)))
				if code == 0 {
					watching = true
					continue
				}
				err = syscall.Errno(code)
			}
			downloader.recordDiagnostic(diagnosticEvent{
				Event: "network.monitor", Level: "warn",
				Message: fmt.Sprintf("%s: %v", subscription.name, err),
			})
		}
		if watching {
			watchWindowsNetworkChanges(changes, func() {
				_, _ = nativeDispatch(nativeInput{Action: "networkChanged"})
			})
		}
	}()
}

func watchWindowsNetworkChanges(changes <-chan struct{}, changed func()) {
	for range changes {
		deadline := time.Now().Add(windowsNetworkMaxDelay)
		timer := time.NewTimer(windowsNetworkQuietPeriod)
	wait:
		for {
			select {
			case _, open := <-changes:
				if !open {
					timer.Stop()
					return
				}
				remaining := time.Until(deadline)
				if remaining <= 0 {
					timer.Stop()
					break wait
				}
				timer.Reset(min(windowsNetworkQuietPeriod, remaining))
			case <-timer.C:
				break wait
			}
		}
		changed()
	}
}
