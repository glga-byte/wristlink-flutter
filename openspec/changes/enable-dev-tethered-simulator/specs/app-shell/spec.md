## MODIFIED Requirements

### Requirement: Devices Destination Placeholder
The system SHALL provide a Devices destination that renders the implemented Garmin device readiness screen using the shared device directory for the active transport.

#### Scenario: Devices destination renders
- **WHEN** the user opens the Devices destination in wireless mode
- **THEN** the system shows physical Garmin devices from the shared device directory with connection, setup, companion install, default watch, and offline readiness states as available

#### Scenario: Devices destination in simulator mode renders
- **WHEN** the developer opens the Devices destination in tethered mode
- **THEN** the system shows the SDK-discovered simulator and its current readiness through the shared device directory

## ADDED Requirements

### Requirement: Settings Destination
The system SHALL provide a Settings destination in the primary tab scaffold with visible rows for default watch, background sending and app information, with Developer Tools available in Android `dev` only.

#### Scenario: Settings destination renders
- **WHEN** the user opens the Settings destination
- **THEN** the system shows settings rows for `Default watch`, `Background sending` and `About WristLink`

#### Scenario: Android DEV settings expose Developer Tools
- **WHEN** the user opens Settings in the Android `dev` flavor
- **THEN** the system also shows a `Developer Tools` row that opens the simulator connection setting

#### Scenario: Developer Tools is unavailable outside supported flavor
- **WHEN** the user opens Settings in the `prod` flavor or a platform without tethered SDK support
- **THEN** the Developer Tools entry is absent and the simulator mode cannot be enabled

## REMOVED Requirements

### Requirement: Settings Destination Placeholder
**Reason**: The Settings destination now exposes a functional Developer Tools entry in the supported DEV flavor.
**Migration**: Use the Settings Destination requirement for standard settings rows and the flavor-gated simulator connection setting.
