## MODIFIED Requirements

### Requirement: Devices Tab Uses Device Directory
The system SHALL render the Devices primary tab from the shared device directory for the selected transport.

#### Scenario: Devices tab opens with physical devices
- **WHEN** the user opens the Devices tab in wireless mode and the device directory has physical devices
- **THEN** the system displays those physical devices with names, readiness details, and status labels derived from shared device state

#### Scenario: Devices tab opens with simulator
- **WHEN** the user opens the Devices tab in tethered mode and the directory has an SDK simulator target
- **THEN** the system displays the simulator with live connection and readiness details

#### Scenario: Devices tab opens with no devices
- **WHEN** the user opens the Devices tab and the device directory has no devices
- **THEN** the system displays a clear empty state and a way to refresh or authorize Garmin devices appropriate to the selected transport

### Requirement: Default Device Emphasis
The system SHALL visually emphasize the default ready device in the Devices tab as the primary send target.

#### Scenario: Default ready device is available
- **WHEN** the physical default device is reachable and the companion app is installed, or the selected simulator is ready in tethered mode
- **THEN** the system presents it as the featured connected/default watch in the Devices tab

#### Scenario: Default device is not ready
- **WHEN** the default target is offline or its app transport endpoint is unavailable
- **THEN** the system does not present it as ready for immediate sending and shows the relevant setup or offline state

### Requirement: Before Sending Guidance
The system SHALL show before-sending guidance appropriate to the active transport on the Devices tab.

#### Scenario: Devices tab renders guidance
- **WHEN** the Devices tab is displayed in wireless mode
- **THEN** the system tells the user to check companion install per device and use the default reachable watch first

#### Scenario: Devices tab renders tethered guidance
- **WHEN** the Devices tab is displayed in tethered mode
- **THEN** the system tells the developer to connect through ADB and run the WristLink Connect IQ app in the simulator

### Requirement: Device Refresh Entry Point
The system SHALL provide a Devices-screen path to refresh Garmin devices through the shared device directory for the selected transport.

#### Scenario: User refreshes devices
- **WHEN** the user requests a device refresh from the Devices tab
- **THEN** the system starts platform discovery or authorization through the shared device directory using the selected transport

#### Scenario: Refresh fails
- **WHEN** platform discovery fails or is cancelled
- **THEN** the system keeps the previous device list for the selected transport and exposes the failure as user-presentable state
- **AND** stale transport readiness is never restored during a mode transition
