## MODIFIED Requirements

### Requirement: Shared Device Models
The system SHALL define typed Dart models for physical Garmin devices and SDK-discovered tethered simulator targets that are reusable across Devices, Default Watch, Share Confirm, and sending flows.

#### Scenario: Device model represents physical watch
- **WHEN** a native discovery adapter returns a physical Garmin device
- **THEN** the system represents it with a stable device id, display name, reachability state, companion install state, and default selection state

#### Scenario: Device model represents simulator
- **WHEN** the Android DEV tethered adapter returns the SDK simulator
- **THEN** the system represents it with a stable simulator target id distinct from physical device ids even if the SDK raw ids match, display name, connection state and transport endpoint readiness

### Requirement: Centralized Readiness Derivation
The system SHALL derive readiness centrally from the active transport's current reachability and app availability evidence.

#### Scenario: Device is ready
- **WHEN** a physical device is reachable and the companion app is installed
- **THEN** the system reports the device as ready for send-target selection

#### Scenario: Device needs setup
- **WHEN** a physical device is nearby or reachable and the companion app is missing
- **THEN** the system reports the device as needing companion setup

#### Scenario: Device is unavailable
- **WHEN** a device is offline or has no current connection
- **THEN** the system reports the device as unavailable for immediate sending

#### Scenario: Simulator is connected
- **WHEN** the active tethered session reports a connected simulator with a usable WristLink app endpoint and acknowledgement registration
- **THEN** the system reports the simulator as ready for a delivery attempt even when application installation status is unknown in the ADB SDK
- **AND** an unknown installation state is represented truthfully

#### Scenario: Simulator has no current transport
- **WHEN** the simulator disconnects, its app endpoint is unavailable or the SDK session is transitioning
- **THEN** the system reports the simulator as unavailable for immediate sending

### Requirement: Device Directory Service
The system SHALL expose a shared local device directory service that provides the active transport's devices, refresh behavior, default-device selection, and send-target readiness.

#### Scenario: Screens read physical devices
- **WHEN** a device-aware screen requests devices in wireless mode
- **THEN** the system provides the current physical device list from the shared local device directory

#### Scenario: User refreshes physical device list
- **WHEN** the user triggers device discovery or authorization refresh in wireless mode
- **THEN** the system calls the native discovery gateway, persists authorized physical devices, and updates the shared physical device list

#### Scenario: Physical native status event arrives
- **WHEN** the current wireless Garmin bridge session emits a status update for a known physical device
- **THEN** the local device directory updates the cached physical device state and persists the updated authorized physical device list

#### Scenario: No devices are available
- **WHEN** the local device directory produces no devices for the selected transport
- **THEN** the system exposes an empty device list with a typed reason that UI can present as an empty state

#### Scenario: Tethered device discovery or status event arrives
- **WHEN** the current tethered SDK session discovers or updates its simulator
- **THEN** the shared directory updates the simulator's state without replacing persisted physical device data

#### Scenario: Transport mode changes
- **WHEN** a switch in either direction is applied
- **THEN** the directory stops exposing readiness from the previous transport and refreshes the selected transport before exposing ready targets

### Requirement: Default Device Selection
The system SHALL store and resolve the user's physical default Garmin device through the shared local device directory and SHALL select the SDK-provided simulator as the active default target in tethered mode.

#### Scenario: User chooses physical default watch
- **WHEN** the user selects a physical device on the Default Watch screen
- **THEN** the local device directory persists that physical device as the default watch and marks it as default in shared physical device state

#### Scenario: Default device disappears
- **WHEN** the persisted physical default device is no longer present in the latest physical device list
- **THEN** the system preserves the stored physical selection but does not return it as an immediately sendable target

#### Scenario: Developer enables tethered mode
- **WHEN** the SDK discovers the simulator in tethered mode
- **THEN** the directory selects it as the active default target and preserves the stored physical default device id

#### Scenario: Developer disables tethered mode
- **WHEN** the developer switches back to wireless
- **THEN** the directory restores the previous physical watch selection with current wireless readiness

### Requirement: Send Target Resolution
The system SHALL provide send-target resolution through the shared local device directory using the active transport's device state.

#### Scenario: Physical default watch is ready
- **WHEN** the physical default watch is reachable with the companion app installed in wireless mode
- **THEN** the system returns that physical watch as the send target

#### Scenario: Active default watch is not ready
- **WHEN** the active default watch is offline or missing the required app transport endpoint
- **THEN** the system returns a typed unavailable reason for Share Confirm and queue behavior

#### Scenario: Simulator default is ready
- **WHEN** the SDK simulator is ready in tethered mode
- **THEN** the system returns that simulator as the send target for the normal point flow
