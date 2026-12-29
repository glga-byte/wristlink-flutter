## Why

WristLink currently initializes the Android Garmin SDK in wireless mode and exposes inert emulator controls. Developers need to send real WristLink messages between an Android emulator and the Connect IQ simulator so they can exercise the normal phone-to-watch workflow without a physical Garmin watch.

## What Changes

- Show Developer Tools in the Android `dev` flavor and replace its current reachability, companion app and state controls with one **Connect IQ Simulator** switch. Hide the entry in `prod` and on platforms without tethered SDK support.
- Default the switch to off (`WIRELESS`), persist its selection and apply changes immediately in either direction without restarting WristLink. Pause new delivery attempts during the transition and allow an active attempt to finish within its existing deadline.
- Use the SDK's `TETHERED` ADB transport to discover and communicate with the actual Connect IQ simulator. Surface its live connection state through the existing shared device directory and send flow.
- Restore the previous physical watch selection when returning to wireless mode. Preserve all queued messages with their original targets, including when a target is in the inactive mode.
- Keep foreground and headless Android bridge composition consistent with the persisted mode. Require actual watch acknowledgements for the normal point delivery outcome.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `emulator-device`: Replace the inert controls with the DEV-only simulator switch and immediate mode transition behavior.
- `app-shell`: Gate Developer Tools by flavor and platform and expose simulator devices through the existing Devices destination.
- `garmin-device-discovery`: Add Android tethered SDK initialization, discovery, status and event registration with explicit session ownership.
- `device-directory`: Represent SDK-backed simulator targets and derive their readiness centrally while preserving physical watch settings.
- `device-settings-storage`: Persist the Android DEV connection mode and retain the existing physical watch settings across switching and restarts.
- `devices-screen`: Display the active simulator with real transport readiness and refresh behavior.
- `send-queue`: Preserve target identity across transport modes and coordinate immediate transitions with foreground/background delivery and acknowledgement lifecycles.

## Impact

- Flutter app composition, Developer Tools, shared device models/directory, typed Garmin gateways, device settings, target selection and queue delivery.
- Android Garmin SDK adapter, flavor-specific mode gating, native settings and engine registration plus focused Flutter and native tests.
- iOS retains its existing SDK connection behavior. Both platforms and flavors require regression verification because the Dart device and queue paths are shared.
- The current Connect IQ SDK dependency and flavor-owned app UUIDs are used. The existing message contract remains applicable to simulator messages and acknowledgements; this change requires no watch-app or contract revision.
