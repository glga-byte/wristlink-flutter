import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wristlink_flutter/features/devices/data/in_memory_device_settings_store.dart';
import 'package:wristlink_flutter/features/devices/data/local_device_directory.dart';
import 'package:wristlink_flutter/features/devices/domain/device_directory.dart';
import 'package:wristlink_flutter/features/devices/domain/garmin_device.dart';
import 'package:wristlink_flutter/features/devices/domain/garmin_transport.dart';
import 'package:wristlink_flutter/features/devices/presentation/devices_screen.dart';
import 'package:wristlink_flutter/features/devices/test_fixtures/device_fixtures.dart';
import 'package:wristlink_flutter/features/garmin_bridge/garmin_device_discovery_gateway.dart';
import 'package:wristlink_flutter/features/garmin_bridge/garmin_transport_mode_gateway.dart';
import 'package:wristlink_flutter/features/home/home_screen.dart';

import '../../support/device_directory_fakes.dart';

void main() {
  testWidgets('Devices tab renders ready, setup, offline, and empty states', (
    tester,
  ) async {
    final directory = LocalDeviceDirectory(
      store: InMemoryDeviceSettingsStore(
        defaultDeviceId: fixtureReadyDevice.id,
        authorizedDevices: const [
          fixtureReadyDevice,
          fixtureSetupDevice,
          fixtureOfflineDevice,
        ],
      ),
      discoveryGateway: const FixedDeviceDiscoveryGateway([
        fixtureReadyDevice,
        fixtureSetupDevice,
        fixtureOfflineDevice,
      ]),
    );
    await directory.load();
    await directory.hydrateTransport();

    await tester.pumpWidget(_App(child: DevicesScreen(directory: directory)));

    expect(find.text('Forerunner 965'), findsOneWidget);
    expect(find.text('connected'), findsOneWidget);
    expect(find.text('setup'), findsOneWidget);
    expect(find.text('offline'), findsOneWidget);
    expect(find.text('BEFORE SENDING'), findsOneWidget);

    final emptyDirectory = LocalDeviceDirectory(
      store: InMemoryDeviceSettingsStore(authorizedDevices: const []),
    );
    await emptyDirectory.load();
    await tester.pumpWidget(
      _App(child: DevicesScreen(directory: emptyDirectory)),
    );

    expect(find.text('No Garmin devices'), findsOneWidget);
  });

  testWidgets('Devices tab renders refresh errors', (tester) async {
    final errorDirectory = LocalDeviceDirectory(
      store: InMemoryDeviceSettingsStore(authorizedDevices: const []),
      discoveryGateway: const _ErrorGateway(),
    );
    await errorDirectory.load();

    await tester.pumpWidget(
      _App(child: DevicesScreen(directory: errorDirectory)),
    );
    await tester.tap(find.byIcon(Icons.refresh_rounded));
    await tester.pumpAndSettle();

    expect(find.text('Garmin Connect is not installed.'), findsOneWidget);
  });

  testWidgets(
    'Devices follows simulator status, refresh and wireless restore',
    (tester) async {
      final mode = _tetheredGateway();
      final discovery = _ModeAwareDiscovery(mode);
      final store = _physicalSettings();
      final directory = LocalDeviceDirectory(
        store: store,
        discoveryGateway: discovery,
        transportModeGateway: mode,
      );
      addTearDown(() async {
        directory.dispose();
        await discovery.close();
        await mode.close();
      });
      await directory.load();
      await directory.hydrateTransport();
      await tester.pumpWidget(_App(child: DevicesScreen(directory: directory)));

      expect(find.text('Simulator'), findsOneWidget);
      expect(find.text('offline'), findsOneWidget);
      expect(find.textContaining('ADB disconnected'), findsOneWidget);
      expect(
        find.textContaining('run the WristLink Connect IQ app'),
        findsOneWidget,
      );
      expect(find.text('Forerunner 965'), findsNothing);

      discovery.setSimulatorStatus(reachable: true);
      await tester.pump();
      expect(find.text('not ready'), findsOneWidget);
      expect(find.textContaining('ADB connected'), findsOneWidget);
      expect(find.textContaining('App endpoint unavailable'), findsOneWidget);

      discovery.endpointReady = true;
      await tester.tap(find.byTooltip('Refresh Garmin devices'));
      await tester.pumpAndSettle();
      expect(discovery.refreshes, [GarminConnectionMode.tethered]);
      expect(find.text('connected'), findsOneWidget);
      expect(find.textContaining('App endpoint ready'), findsOneWidget);
      expect(find.textContaining('Companion installed'), findsNothing);

      mode.emit(
        GarminTransportState(
          session: mode.state.session,
          isTransitioning: true,
        ),
      );
      await tester.pump();
      expect(find.text('Switching Garmin connection…'), findsOneWidget);
      expect(find.text('connected'), findsNothing);
      expect(
        tester
            .widget<IconButton>(
              find.widgetWithIcon(IconButton, Icons.refresh_rounded),
            )
            .onPressed,
        isNull,
      );

      await mode.setMode(GarminConnectionMode.wireless);
      await tester.pumpAndSettle();
      expect(find.text('Simulator'), findsNothing);
      expect(find.text('Forerunner 965'), findsOneWidget);
      expect(find.textContaining('Default watch'), findsOneWidget);
      expect(find.text('connected'), findsOneWidget);
      expect(directory.defaultDeviceId, fixtureReadyDevice.id);
      expect(await store.readDefaultDeviceId(), fixtureReadyDevice.id);
    },
  );

  testWidgets('Default Watch presents the automatic simulator selection', (
    tester,
  ) async {
    final mode = _tetheredGateway();
    final discovery = _ModeAwareDiscovery(mode);
    final store = _physicalSettings();
    final directory = LocalDeviceDirectory(
      store: store,
      discoveryGateway: discovery,
      transportModeGateway: mode,
    );
    addTearDown(() async {
      directory.dispose();
      await discovery.close();
      await mode.close();
    });
    await directory.load();
    await directory.hydrateTransport();
    await tester.pumpWidget(
      _App(child: DefaultWatchScreen(directory: directory)),
    );

    ListTile simulatorTile() =>
        tester.widget<ListTile>(find.widgetWithText(ListTile, 'Simulator'));
    expect(simulatorTile().selected, isTrue);
    expect(simulatorTile().onTap, isNull);
    expect(find.textContaining('ADB disconnected'), findsOneWidget);
    expect(
      find.textContaining('run the WristLink Connect IQ app'),
      findsOneWidget,
    );

    discovery.setSimulatorStatus(reachable: true, endpointReady: true);
    await tester.pump();
    expect(simulatorTile().selected, isTrue);
    expect(find.textContaining('App endpoint ready'), findsOneWidget);

    await mode.setMode(GarminConnectionMode.wireless);
    await tester.pumpAndSettle();
    final watch = tester.widget<ListTile>(
      find.widgetWithText(ListTile, 'Forerunner 965'),
    );
    expect(watch.selected, isTrue);
    expect(watch.onTap, isNotNull);
    expect(find.text('Simulator'), findsNothing);
  });

  testWidgets('Default Watch screen updates shared default selection', (
    tester,
  ) async {
    final directory = LocalDeviceDirectory(
      store: InMemoryDeviceSettingsStore(
        defaultDeviceId: fixtureReadyDevice.id,
        authorizedDevices: const [fixtureReadyDevice, fixtureSetupDevice],
      ),
    );
    await directory.load();

    await tester.pumpWidget(
      _App(child: DefaultWatchScreen(directory: directory)),
    );
    await tester.tap(find.text('Fenix 7'));
    await tester.pumpAndSettle();

    expect(directory.defaultDeviceId, fixtureSetupDevice.id);
  });

  testWidgets('Send screen consumes shared send-target resolution', (
    tester,
  ) async {
    final directory = LocalDeviceDirectory(
      store: InMemoryDeviceSettingsStore(
        defaultDeviceId: fixtureReadyDevice.id,
        authorizedDevices: const [fixtureReadyDevice],
      ),
      discoveryGateway: const FixedDeviceDiscoveryGateway([fixtureReadyDevice]),
    );
    await directory.load();
    await directory.hydrateTransport();

    await tester.pumpWidget(
      _App(child: SendScreen(deviceDirectory: directory)),
    );

    expect(find.text('Forerunner 965 found'), findsOneWidget);
    expect(find.text('Companion app installed'), findsOneWidget);

    await directory.refreshDevices();
    await tester.pump();

    expect(find.text('Forerunner 965 found'), findsOneWidget);
  });
}

FakeTransportModeGateway _tetheredGateway() => FakeTransportModeGateway(
  const GarminTransportState(
    session: (mode: GarminConnectionMode.tethered, generation: 1),
    isTransitioning: false,
  ),
);

InMemoryDeviceSettingsStore _physicalSettings() => InMemoryDeviceSettingsStore(
  defaultDeviceId: fixtureReadyDevice.id,
  authorizedDevices: const [fixtureReadyDevice],
);

class _ModeAwareDiscovery implements GarminDeviceDiscoveryGateway {
  _ModeAwareDiscovery(this.mode);

  final FakeTransportModeGateway mode;
  final refreshes = <GarminConnectionMode>[];
  final _updates = StreamController<GarminDevice>.broadcast(sync: true);
  bool _reachable = false;
  bool endpointReady = false;

  GarminDevice get _simulator => GarminDevice(
    id: const GarminDeviceId('tethered:12345'),
    name: 'Simulator',
    reachability: _reachable
        ? DeviceReachability.reachable
        : DeviceReachability.offline,
    companionInstallState: CompanionInstallState.unknown,
    transportMode: GarminConnectionMode.tethered,
    sessionGeneration: mode.state.session.generation,
    transportEndpointReady: endpointReady,
  );

  void setSimulatorStatus({
    required bool reachable,
    bool endpointReady = false,
  }) {
    _reachable = reachable;
    this.endpointReady = endpointReady;
    _updates.add(_simulator);
  }

  @override
  Stream<GarminDevice> get deviceUpdates => _updates.stream;

  @override
  Future<List<GarminDevice>> discoverDevices() async {
    refreshes.add(mode.state.session.mode);
    return _currentDevices;
  }

  @override
  Future<List<GarminDevice>> hydrateTransport(
    List<GarminDevice> authorized,
  ) async => _currentDevices;

  List<GarminDevice> get _currentDevices =>
      mode.state.session.mode == GarminConnectionMode.tethered
      ? [_simulator]
      : [
          fixtureReadyDevice.copyWith(
            sessionGeneration: mode.state.session.generation,
          ),
        ];

  Future<void> close() => _updates.close();
}

class _ErrorGateway implements GarminDeviceDiscoveryGateway {
  const _ErrorGateway();

  @override
  Stream<GarminDevice> get deviceUpdates => const Stream<GarminDevice>.empty();

  @override
  Future<List<GarminDevice>> discoverDevices() async {
    throw const GarminDiscoveryError(
      GarminDiscoveryErrorCode.garminConnectMissing,
      'Garmin Connect missing',
    );
  }

  @override
  Future<List<GarminDevice>> hydrateTransport(
    List<GarminDevice> authorizedDevices,
  ) async => authorizedDevices;
}

class _App extends StatelessWidget {
  const _App({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(home: Scaffold(body: child));
  }
}
