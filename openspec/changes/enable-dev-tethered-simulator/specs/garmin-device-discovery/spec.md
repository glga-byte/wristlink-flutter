## MODIFIED Requirements

### Requirement: Android SDK Device Discovery
The system SHALL provide an Android native adapter for Garmin Connect IQ Mobile SDK device discovery, status, companion app install state and normalized Garmin device payloads in the selected transport mode.

#### Scenario: Android adapter lists devices
- **WHEN** Android wireless Garmin SDK discovery succeeds
- **THEN** the system returns physical Garmin devices with stable ids, display names, reachability state, companion install state, and normalized metadata fields shared with iOS

#### Scenario: Android adapter lists simulator device
- **WHEN** discovery succeeds in Android DEV tethered mode
- **THEN** the system returns the SDK-provided simulator device with its raw native id, display name, current connection status and explicit simulator transport identity

#### Scenario: Android adapter maps bridge failure
- **WHEN** Android Garmin SDK discovery or status lookup fails
- **THEN** the system maps the failure to a clear domain error without leaking native exception details to UI code

#### Scenario: Android adapter serializes SDK callbacks
- **WHEN** Android Garmin SDK callbacks resolve companion state, status events, initialization, or timeout completion
- **THEN** the system mutates bridge state and completes Flutter method or event results from the main thread through an idempotent completion path

## ADDED Requirements

### Requirement: Android DEV Transport Selection
The native adapter SHALL use `WIRELESS` by default and SHALL support `TETHERED` through ADB only in the Android `dev` flavor. The adapter SHALL have one current SDK transport session shared by foreground and background engines.

#### Scenario: Wireless mode requires Garmin Connect
- **WHEN** the Android SDK initializes in wireless mode without its required Garmin companion service
- **THEN** the existing Garmin Connect missing outcome is returned

#### Scenario: Tethered mode does not require Garmin Connect
- **WHEN** Android DEV initializes in tethered mode on an emulator without Garmin Connect installed
- **THEN** the adapter initializes the ADB connection and discovers the SDK simulator device

#### Scenario: Transport changes while SDK is initialized
- **WHEN** the developer selects a different mode
- **THEN** the adapter retires the previous SDK session, invalidates its transport cache and registrations, initializes the selected session and refreshes current device and app state
- **AND** late callbacks from the retired session cannot publish readiness or acknowledgement outcomes for the new session

#### Scenario: Simulator connects or disconnects
- **WHEN** the SDK reports a change in ADB simulator connectivity
- **THEN** the adapter emits current connection state and reconciles the simulator app transport endpoint and acknowledgement registration

#### Scenario: Unsupported mode is requested
- **WHEN** a production Android app receives a request to enable tethered mode, including a direct native channel request
- **THEN** the adapter rejects the request and remains in wireless mode
