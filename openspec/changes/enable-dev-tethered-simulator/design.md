## Context

Android `GarminDeviceBridge` owns a process-wide Connect IQ instance and currently initializes it with `WIRELESS`. It checks for installed Garmin packages before SDK initialization, queries known devices and application information, then registers device and app events against a transport snapshot. Foreground and WorkManager Flutter engines share that bridge through `WristLinkEngineBridgeRegistrar`. Each Dart engine creates a `LocalDeviceDirectory` and delivery coordinator using the durable queue and device settings.

The cached Android Mobile SDK 2.4.0 exposes `ConnectIQ.IQConnectType.TETHERED`. Its ADB strategy returns a single known device called `Simulator` with raw id `12345`, reports its actual ADB connection status and returns a configured `IQApp` handle with `UNKNOWN` installation status while connected. The current physical-only id codec, installed-app gate and identity-based callback checks need explicit tethered behavior for end-to-end sending. The SDK's `getInstance(context, type)` can retire an existing instance when the type changes, so instance acquisition must belong to the serialized transition lifecycle.

See [Garmin's Android SDK documentation](https://developer.garmin.com/connect-iq/core-topics/mobile-sdk-for-android/) and [ADB simulator communication documentation](https://developer.garmin.com/connect-iq/articles/core-topics/Communicating_with_Mobile_Apps.html).

## Goals / Non-Goals

**Goals**

- One immediate DEV-only mode control and one authoritative selected transport across Flutter engines and restarts.
- Real SDK discovery and two-way point message communication with the simulator through the existing queue and app-message acknowledgement contracts.
- Explicit simulator identity and readiness with durable physical-device settings and safe transitions across concurrent delivery triggers.
- Existing physical delivery, flavor identifiers, native boundaries and recovery semantics continue to work.

**Non-Goals**

- iOS tethering, synthetic emulator devices, manually adjustable reachability or installation state, and Connect IQ watch-app changes.
- Message contract revisions, new wire payload shapes, custom networking protocols, and simulator port configuration in the settings UI.

## Decisions

### Flavor and platform gating

Use the actual Flutter app flavor and Android platform for Settings visibility, with an injectable capability in widget tests. Independently enforce the Android `dev` flavor at the native bridge boundary using build-owned configuration. Both dev debug and dev release builds can use the toggle. Include the Android network permission in the dev flavor where required for the SDK's ADB socket.

Give Developer Tools one adaptive switch labeled `Connect IQ Simulator` and the subtitle `Connect to the Garmin simulator over ADB`. The page loads the stored setting from the typed controller, disables the switch while a change is pending and surfaces typed storage or SDK errors. Remove the obsolete mode grids and current-state card. The Settings row leads to this page only where the capability is supported.

Flavor gating applies even to a direct channel call in production. Debug-build gating would exclude DEV release builds and expose the feature in prod debug builds.

### One process-wide transport mode and generation

Use a typed Dart transport-mode gateway backed by the Android Garmin bridge. Store the preference as a simple native key/value in the dev app's existing settings persistence. Its values are `wireless` and `tethered`, with absent or unrecognized values selecting wireless. The native mode owner reads the setting before the first SDK request in either foreground or headless execution and publishes the selected mode and session generation to registered engines. Native initialization and preference updates share one authority. A mode change cannot be initiated in production, and the settings controller cannot write an independent competing preference.

A mode change uses the following sequence.

1. Acquire exclusive transition admission, block new delivery attempts and clear current published readiness. Keep the retiring session's active app acknowledgement registration until its delivery finishes or reaches the existing recovery deadline.
2. Await existing admitted attempts and persist their outcomes with the Dart coordinator. Complete storage of the selected preference before starting the replacement transport. If storage fails, report it and resume the previous mode.
3. Invalidate previous SDK initialization, query generations, transport cache and device/app registrations. Perform SDK shutdown and construct the selected Connect IQ strategy through the bridge's SDK owner. Guard asynchronous initialization, timeout, shutdown, discovery and status callbacks with the session and query generations.
4. Initialize without launching Garmin Connect UI during a transport transition or background hydration. Apply the Garmin package preflight only for wireless. Query the new mode, register current events and publish the selected mode and fresh readiness to Flutter. On initialization failure, expose the selected mode with the connection error and unavailable readiness so refresh or another switch can recover.
5. Reopen admission and trigger the shared delivery drain for eligible targets. The UI leaves its switching state after the transition completes.

Switching the SDK at the next restart would simplify ownership but fail the requested immediate behavior. Calling `getInstance` directly from a toggle handler would allow startup/hydration calls and old shutdown callbacks to race with the replacement SDK.

### SDK-backed simulator identity and app endpoint readiness

Keep canonical physical ids as `physical:<raw-native-id>`. Introduce a distinct canonical simulator id `tethered:<raw-native-id>` for Android DEV SDK-discovered targets and include transport identity in native discovery/update payloads and Android send requests. Continue to keep native caches under raw SDK ids within the current session. Extend typed Dart mapping and validation at the transport boundary and require the native send adapter to validate mode before raw id lookup. Legacy physical queue records remain readable and sendable. Legacy synthetic `emulator:` ids remain unsupported.

A fixed SDK id may coincide with a physical watch's numeric id. Canonical namespaces and native transport validation prevent a collision or a stale engine from delivering to the wrong target. Model the simulator using the shared device domain with explicit tethered transport semantics. The actual SDK provides the device name, raw id and ADB reachability. Verify the app handle uses the flavor-owned UUID and that app event registration is usable. SDK 2.4.0 supplies `UNKNOWN` installation state for the tethered handle, so preserve that state and derive tethered readiness from current ADB connectivity, app handle availability and acknowledgement registration. Keep physical readiness's installed-app requirement intact.

Run the SDK endpoint lookup and reconcile registrations on simulator connection, reconnection, and refresh. Publish it as unavailable on disconnect. The SDK uses its ADB listener for status and app message events. Validate callback behavior against the actual 2.4.0 SDK, including reconstructed device and app objects. Use session and registration generations plus stable SDK identities to reject retired callbacks while accepting legitimate callbacks from the current registration. A successful send remains a transport result and the Dart coordinator still requires a contract-valid acknowledgement for points.

### Shared directory with mode-specific projection

Keep the existing physical authorized-device cache and physical default-watch keys. Load the physical cache as persisted descriptors; invalidate snapshot reachability until live hydration. In tethered mode project the SDK-discovered simulator through the same shared directory and select the SDK's sole known simulator target automatically as the active default. Its readiness is derived from the current tethered session, including after process restart. The fixed SDK id makes a separate durable simulator default preference unnecessary. Return to the preserved physical selection and refreshed current wireless device state when switched off. Tethered queries and events must never replace persisted physical descriptors.

Route mode events to the shared directory in each active Flutter engine. Ignore late responses and updates bearing an obsolete transport/session generation. Keep the existing Devices, Default Watch and point flow bound to this shared state. While switching, present the target as unavailable for immediate sending. In tethered mode the existing Devices view presents the real simulator and ADB guidance.

### Delivery admission and session ownership

The existing drain owner is local to each Dart coordinator. Both foreground and background engines can resolve a target and claim different rows, so simply waiting for the foreground drain would permit a race during SDK replacement.

Extend the existing shared Android bridge session owner with transport-attempt admission scoped to the current mode, session and engine. In Android DEV the Dart delivery coordinator acquires admission after target resolution and before the existing message-specific atomic queue claim. A denied or stale admission leaves the message pending. Hold admission through the existing attempt's durable transport and acknowledgement outcome and release it on completion, including failure and unsuccessful claim. Mode switching first closes admission across both engines, waits for admitted work to settle, then replaces the session. Preserve acknowledgement event processing on the old session until admitted work finishes. Validate the session again at the actual native send boundary so stale requests cannot reach another session.

Account for headless execution budget expiry and engine detachment. Session admission must have bounded cleanup and late releases must be scoped to their original token. Use the existing durable sending state and acknowledgement recovery deadline through the Dart coordinator when an engine is interrupted. Keep the transition closed to new attempts until prior-mode in-flight records have settled or the existing recovery path marks unknown outcomes terminal. Avoid extending the existing delivery deadlines just to wait for switching. The native adapter owns admission, SDK callbacks and transport session lifecycle. Dart owns the queue, claim, actual acknowledgement validation and retry decisions.

Records targeting the inactive mode remain pending with their original canonical target, envelope and message id. Queue delivery still resolves the persisted target before claim, so restoration of a different mode's default cannot retarget existing work. Share Confirm, pending record retries, device updates, startup, foreground and WorkManager continue through the shared delivery coordinator. The unchanged iOS transport has no mode switch and retains its supported hydration composition.

### Tethered socket writes and disconnect recovery

Live verification showed that Connect IQ Mobile SDK 2.4.0 synchronously writes to the ADB socket inside `sendMessage`. Run that tethered SDK call on a serial native worker shared by the foreground and headless engines. Keep bridge state, admission validation, and Flutter method and event completion on the main thread. Bind the queued write to the SDK instance, session generation, engine, target, admission, and existing deadline. Validate its eligibility at dispatch and use a thread-safe start and cancellation check at the worker boundary. Route SDK callbacks and thrown errors to the existing one-shot main-thread completion path.

A transport replacement must cancel unstarted work for the retiring session and prevent an active write from using a replacement ADB client. Wait for the retiring write to finish, or close the old connection to unblock it, within the existing retirement bound. If retirement cannot be confirmed, surface the existing unavailable outcome and require recovery before opening admission. A timeout before the write starts can defer the point. A timeout after the write starts can leave delivery uncertain. Keep a possibly transmitted point in Dart's existing acknowledgement recovery path and require explicit retry with the same id if its deadline expires. Retain the old acknowledgement registration while the admitted attempt can still settle.

Trace **adb Connection → Release** and **Start** through the SDK socket, device-status callback, native query result, and Dart directory update in the same session. Use the first reliable indication that the client closed to clear endpoint readiness and reconcile app-event registration. Share that reconciliation across live events and refresh. Reconnect readiness requires a current client, a usable app handle, and current acknowledgement registration. Guard disconnect observations and refresh completions with the existing session and query ownership so an older observation cannot undo a newer connection. If Release leaves the client open, establish and record the actual socket-close trigger before choosing a fallback.

## Risks / Trade-offs

- SDK 2.4.0 tethered app information is a transport handle with unknown installation state → derive tethered readiness explicitly and verify a real watch-side acknowledgement. Do not equate transport acceptance with a successful point.
- SDK connection events and acknowledgements may contain recreated or simulator-specific app metadata → verify actual callback and configured-UUID routing using the SDK; accept only events belonging to the current registered session and retain raw-map acknowledgement validation in Dart. Document any SDK limitation found with the local simulator.
- Mode switching can briefly wait for an in-flight acknowledgement → indicate progress, block additional toggle actions and use the existing bounded delivery/recovery time limits.
- Late callbacks, a process restart or a background engine ending mid-transition could expose stale readiness → use generation-scoped transport admission, invalidate readiness on hydration, restore the selected mode from durable settings and apply existing queue recovery rules.
- Tethered mode depends on the developer workstation forwarding port 7381 and the watch simulator running the WristLink DEV Connect IQ app → document the manual setup and verify connection, actual message receipt, acknowledgement, disconnect/reconnect and both switch directions with an existing Android emulator and Connect IQ simulator.

## Migration Plan

Existing installations have no transport preference and start in wireless mode. Existing `physical:` device ids, authorized-device settings and queue rows retain their current representations. Tethered records use the new namespace and may be delivered only in Android DEV tethered mode. No message schema or companion app UUID migration is required. Update `AGENTS.md` to replace the inert emulator-specific guidance with the resulting mode and identity rules, and add developer setup instructions to the repository README. If Paper design files are updated, refresh their corresponding checked-in PNG snapshots in the same change.
