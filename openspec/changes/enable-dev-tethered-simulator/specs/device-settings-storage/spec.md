## ADDED Requirements

### Requirement: Durable DEV Transport Mode
The system SHALL persist the Android `dev` Garmin connection mode independently of physical watch settings and share it with foreground and background Android composition.

#### Scenario: Developer changes transport mode
- **WHEN** the developer selects wireless or tethered mode
- **THEN** the selected mode is persisted for subsequent SDK initialization

#### Scenario: DEV process starts with no stored mode
- **WHEN** Android `dev` starts without a valid stored transport preference
- **THEN** it selects wireless mode

#### Scenario: DEV process restarts in tethered mode
- **WHEN** a foreground or background Android DEV engine starts with tethered mode persisted
- **THEN** it initializes the selected transport and derives simulator readiness from current SDK state

#### Scenario: Physical settings survive simulator mode
- **WHEN** a developer enters tethered mode or discovers its simulator
- **THEN** the persisted physical authorized-device cache and physical default watch selection are preserved for return to wireless mode

#### Scenario: Production ignores tethered preference
- **WHEN** a production Android process initializes its Garmin transport with any stored preference
- **THEN** it uses wireless mode
