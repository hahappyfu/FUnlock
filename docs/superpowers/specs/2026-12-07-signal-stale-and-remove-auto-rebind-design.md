# Signal Stale UI Freshness & Remove Silent Auto-Rebind Design

**Date:** 2026-12-07
**Status:** Approved

## Intent & Problem

Production logs from 2026-12-07 (`08:29`–`09:35`) revealed two coupled defects:

1. **Menu bar RSSI frozen on stale value (3m34s+ after disconnect)**:
   - After a monitored BLE peripheral disconnects with no further samples, `FUnLockCoordinator.handleSignalTimeoutTick()` resets `signalLostCount = 0` and overwrites `lastReceiveTime = Date()` whenever `lockOnIdle && isUserInputActive`.
   - As a result, `markSignalLost()` never fires, `manager.rssi` stays non-nil, and `MenuBarPopoverView` continues rendering the last cached `fun.signalSnapshot().effectiveRSSI` (e.g., `-70 dBm / 信号良好`) indefinitely while the user is at the keyboard.
2. **Silent GATT auto-rebind hijacking nearby Apple Watches**:
   - After 180s without real BLE samples (`pairingCheck`), `armAutoRebind()` accepted any nearby Apple device (`rssi >= -75`, `0x4C 0x00`) whose GATT Model Number (`0x2A24`) starts with `"Watch"`.
   - In an office environment, this silently rebound the user's Mac to coworkers' Apple Watch Series 10 and Watch7,17 four+ times in one morning — a **security boundary breach**, since a rebound third-party watch can influence unlock/presence state.

## Goals

- Decouple **UI signal freshness** from **`lockOnIdle` auto-lock suppression**: UI must transition to `-- dBm` / `无信号` (`connected = false`) shortly after real BLE samples stop, while `lockOnIdle` continues suppressing auto-lock without touching `presence`, `effectiveRSSI`, or `pipeline`.
- Eliminate silent auto-rebind so FUnlock never binds to an unverified nearby Apple Watch; retain the 180s `pairingCheck` notification that guides the user to re-pair and re-select manually.

## Approaches Considered

### Issue 1: UI Signal Freshness
- **Approach A (Selected): Event-driven `.signalStale` deadline in `FUn` + `lastRealSampleTime` in `isDeviceSignalAlive()`**
  - Add `.signalStale` to `DeadlineID` (runtime-only, like `.pairingCheck`).
  - Interval: `FUn.signalStaleInterval(forPollInterval:) = max(15.0, pollInterval * 2.0 + 2.0)` (15s for 0.5s/2s poll, 18s for 8s slow poll).
  - Rescheduled on every real BLE sample (`updateMonitoredPeripheral`).
  - On expiry (`handleSignalStaleTick`), verify `lastRealSampleTime` is actually stale, reset `displayRSSIDispatchThrottler`, and dispatch **only** `delegate?.updateRSSI(rssi: nil, active: false)` — leaving `presence`, `effectiveRSSI`, `pipeline`, and lock timers untouched.
  - Cancel on `startMonitor`, `invalidateAllTimers`, `unbindDevice`, `markSignalLost`, and `scannerDidPowerOff`.
  - `isDeviceSignalAlive()` reads `lastRealSampleTime` (returns `false` if `nil`).
- **Approach B (Rejected): UI-only freshness check in `MenuBarPopover` / `OverviewView`**
  - Would require UI polling while open and leave `manager.connected` / menu bar icon out of sync.

### Issue 2: Auto-Rebind Security Boundary
- **Approach 2A (Selected): Remove silent auto-rebind completely; keep 180s `pairingCheck` notification**
  - Remove `autoRebindActive`, `armAutoRebind()`, `disarmAutoRebind()`, `autoRebindArmed`, `isWatchModel`, `shouldAcceptAutoRebindCandidate`, `autoRebindRSSIFloor`, `autoRebindVerified`, `applyAutoRebind`, `rebindArmedAt`, `autoRebindGracePeriod`.
  - `AppDelegate.devicePairingMayHaveExpired()` immediately delivers the local notification (subject to `shouldWarnPairingExpired` and `hasNotifiedPairingExpired`), which opens the Overview device list on tap.
- **Approach 2B/2C (Rejected): GATT Serial (`0x2A25`) or Model (`0x2A24`) + tighter RSSI floor**
  - watchOS generally does not expose `0x2A25` over BLE; `0x2A24` cannot distinguish two identical Watch models in the same office.
