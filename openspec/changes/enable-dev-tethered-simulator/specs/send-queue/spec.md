## MODIFIED Requirements

### Requirement: Durable Send Queue
The system SHALL persist every submitted point envelope, selected canonical device target id, timestamps, status, and failure information so queue state survives app and device restarts.

#### Scenario: Point is submitted
- **WHEN** a valid point is submitted for a configured physical watch or the selected Android DEV simulator
- **THEN** the system persists it as pending before attempting native transport

#### Scenario: App restarts with queued records
- **WHEN** WristLink starts after one or more records were persisted
- **THEN** the system restores the records with the same message ids, target device ids, payloads, timestamps, and recoverable states

#### Scenario: Persistence fails
- **WHEN** the queue cannot durably store a point
- **THEN** the system does not invoke Garmin transport and reports that the point was not queued

#### Scenario: A stored queue row is corrupted
- **WHEN** the queue restores a row whose stored fields or envelope cannot be decoded safely
- **THEN** the system quarantines that row, never sends its corrupt data, preserves and exposes all unaffected rows, and surfaces a persistent diagnosable storage issue with explicit recovery or removal

### Requirement: Stable Physical Target Identity
The system SHALL store physical watch targets and SDK simulator targets as distinct canonical Dart device ids and SHALL explicitly convert them to the raw platform-specific ids used by the native Garmin SDK at the typed transport boundary. Native transport SHALL validate the target's transport identity against the active SDK session.

#### Scenario: Android discovered target is sent
- **WHEN** Android wireless discovery returns a numeric Garmin device id and a queue record later targets the resulting canonical physical id
- **THEN** the send channel passes the original numeric id without the Dart `physical:` namespace prefix and native lookup resolves the discovered physical device in wireless mode

#### Scenario: iOS discovered target is sent
- **WHEN** iOS discovery returns a Garmin device UUID and a queue record later targets the resulting canonical physical id
- **THEN** the send channel passes the original UUID without the Dart `physical:` namespace prefix and native lookup resolves the authorized device

#### Scenario: Android tethered target is sent
- **WHEN** Android DEV tethered discovery returns a simulator device and a queue record targets its canonical simulator id
- **THEN** the send channel passes the original numeric SDK id with explicit tethered transport identity and resolves it only in a current tethered session

#### Scenario: Invalid target reaches the typed send boundary
- **WHEN** a send request contains an empty, malformed or unsupported canonical Dart device id
- **THEN** the typed Dart gateway rejects it before invoking native Garmin transport

#### Scenario: Raw device ids collide across modes
- **WHEN** a wireless device and a tethered simulator have the same raw SDK device id
- **THEN** their canonical targets remain distinct and neither can be sent through the other's transport session

## ADDED Requirements

### Requirement: Safe Delivery Across Transport Mode Changes
The system SHALL coordinate Android DEV transport selection with foreground and background queue delivery so every record retains its target and persisted acknowledgement lifecycle during switching.

#### Scenario: Developer switches mode during an active send
- **WHEN** the developer changes transport mode while a delivery attempt is active
- **THEN** the system stops admitting new attempts, allows the active attempt and acknowledgement processing to complete within existing bounded recovery rules, and persists the outcome before retiring the SDK session
- **AND** the mode transition then refreshes device and app state and resumes eligible delivery without requiring an app restart

#### Scenario: Pending target belongs to another mode
- **WHEN** the queue drains with a pending target that belongs to the inactive connection mode
- **THEN** the record remains pending with its original target, message id and payload until its transport is active and ready

#### Scenario: Headless worker races a mode transition
- **WHEN** foreground and background processes or isolates attempt discovery, delivery or a transport transition concurrently
- **THEN** new delivery claims are gated during the transition and stale transport requests cannot send through a different mode or release the wrong session's admission

#### Scenario: Simulator acknowledges a point
- **WHEN** a point delivery in tethered mode receives an actual matching watch acknowledgement
- **THEN** the queue applies the same contract-defined durable outcome used for physical watches

#### Scenario: Simulator does not acknowledge a point
- **WHEN** a simulator accepts transport but no matching watch acknowledgement arrives before its existing deadline
- **THEN** the system applies the same unknown-delivery or timeout handling used for physical watches and requires explicit retry of terminal unknown outcomes
