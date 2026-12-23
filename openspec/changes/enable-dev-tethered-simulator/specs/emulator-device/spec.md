## ADDED Requirements

### Requirement: Developer Tools Simulator Switch
The Android `dev` flavor SHALL provide a Developer Tools settings screen with one interactive Connect IQ Simulator switch that selects the Garmin SDK transport. The switch SHALL be off by default and SHALL reflect the persisted selection.

#### Scenario: Developer Tools layout opens
- **WHEN** the developer opens Developer Tools from Settings in Android `dev`
- **THEN** the system displays a single `Connect IQ Simulator` switch with a description of its ADB connection behavior
- **AND** the reachability, companion app and inert current state controls are absent

#### Scenario: Simulator mode is enabled
- **WHEN** the developer turns the switch on
- **THEN** the system immediately initiates a transition to `TETHERED` mode without requiring an app restart

#### Scenario: Simulator mode is disabled
- **WHEN** the developer turns the switch off
- **THEN** the system immediately initiates a transition to `WIRELESS` mode without requiring an app restart

#### Scenario: Mode transition is in progress
- **WHEN** a mode transition is waiting for active delivery or SDK reinitialization
- **THEN** the screen indicates that a transition is in progress and disables repeated switch actions until the transition completes or fails

#### Scenario: Transport initialization fails
- **WHEN** the selected transport cannot be initialized
- **THEN** the system presents a recoverable connection error and the selected mode without reporting a ready device
- **AND** the developer can switch modes again or retry discovery

#### Scenario: Simulator setting is restored
- **WHEN** Android `dev` starts with a previously persisted simulator mode
- **THEN** the switch and SDK use that selected mode

## REMOVED Requirements

### Requirement: Inert Developer Tools Layout
**Reason**: Developer Tools controls now select the actual SDK connection mode.
**Migration**: Replace the old emulator device, reachability and companion app controls with the Connect IQ Simulator switch.
