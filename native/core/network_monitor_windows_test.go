package core

import (
	"testing"
	"testing/synctest"
	"time"
)

func TestWindowsNetworkChangesDebounce(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		changes := make(chan struct{})
		defer close(changes)
		var notifications int
		go watchWindowsNetworkChanges(changes, func() { notifications++ })

		changes <- struct{}{}
		time.Sleep(windowsNetworkQuietPeriod / 2)
		changes <- struct{}{}
		time.Sleep(windowsNetworkQuietPeriod / 2)
		synctest.Wait()
		if notifications != 0 {
			t.Fatalf("notified before the quiet period: %d", notifications)
		}
		time.Sleep(windowsNetworkQuietPeriod / 2)
		synctest.Wait()
		if notifications != 1 {
			t.Fatalf("want one notification for the burst, got %d", notifications)
		}

		changes <- struct{}{}
		time.Sleep(windowsNetworkQuietPeriod)
		synctest.Wait()
		if notifications != 2 {
			t.Fatalf("want one notification for each burst, got %d", notifications)
		}
	})
}

func TestWindowsNetworkChangesCapDelay(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		changes := make(chan struct{})
		defer close(changes)
		var notifications int
		go watchWindowsNetworkChanges(changes, func() { notifications++ })

		deadline := time.Now().Add(windowsNetworkMaxDelay)
		for time.Now().Before(deadline) {
			changes <- struct{}{}
			time.Sleep(min(windowsNetworkQuietPeriod/2, time.Until(deadline)))
		}
		synctest.Wait()
		if notifications != 1 {
			t.Fatalf("want one notification by the maximum delay, got %d", notifications)
		}
	})
}
