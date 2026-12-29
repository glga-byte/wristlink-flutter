import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wristlink_flutter/app/platform/garmin_transport_mode_gateway_provider.dart';
import 'package:wristlink_flutter/app/wristlink_app.dart';
import 'package:wristlink_flutter/app/wristlink_app_composition.dart';
import 'package:wristlink_flutter/features/devices/data/device_settings_store.dart';
import 'package:wristlink_flutter/features/devices/data/in_memory_device_settings_store.dart';
import 'package:wristlink_flutter/features/devices/domain/garmin_transport.dart';
import 'package:wristlink_flutter/features/garmin_bridge/garmin_device_discovery_gateway.dart';
import 'package:wristlink_flutter/features/garmin_bridge/garmin_transport_mode_gateway.dart';
import 'package:wristlink_flutter/features/send_point/data/point_draft_parser.dart';
import 'package:wristlink_flutter/features/send_point/data/shared_point_parser.dart';

import 'support/device_directory_fakes.dart';
import 'support/send_point_ui_fakes.dart';

void main() {
  const garminDevicesChannel = MethodChannel('wristlink/garmin_devices');

  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized();
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(garminDevicesChannel, null);
  });

  testWidgets('renders the primary tab scaffold and initial Send destination', (
    tester,
  ) async {
    await tester.pumpWidget(_testApp());
    await tester.pumpAndSettle();

    expect(find.text('Send'), findsOneWidget);
    expect(find.text('Queue'), findsOneWidget);
    expect(find.text('Devices'), findsOneWidget);
    expect(find.text('Settings'), findsOneWidget);
    expect(find.text('Send to watch'), findsOneWidget);
    expect(find.text('Share a place from Maps'), findsOneWidget);
    expect(find.byIcon(Icons.send_rounded), findsOneWidget);
    expect(find.byIcon(Icons.format_list_bulleted_rounded), findsOneWidget);
    expect(find.byIcon(Icons.watch_outlined), findsOneWidget);
    expect(find.byIcon(Icons.settings_outlined), findsOneWidget);
    expect(find.byIcon(Icons.location_on_outlined), findsOneWidget);
    expect(find.text('Manual point'), findsOneWidget);
    expect(find.byIcon(Icons.add_location_alt_outlined), findsOneWidget);
    expect(find.text('Timer'), findsOneWidget);
    expect(find.byIcon(Icons.timer_outlined), findsOneWidget);

    await tester.scrollUntilVisible(find.text('Note'), 120);

    expect(find.text('Note'), findsOneWidget);
    expect(find.byIcon(Icons.description_outlined), findsOneWidget);

    await tester.scrollUntilVisible(find.text('Command'), 120);

    expect(find.text('Command'), findsOneWidget);
    expect(find.byIcon(Icons.code_rounded), findsOneWidget);
  });

  testWidgets('switches between primary tab destinations', (tester) async {
    await tester.pumpWidget(_testApp());
    await tester.pumpAndSettle();

    await tester.tap(find.text('Queue'));
    await tester.pumpAndSettle();

    expect(find.text('ALL PROGRESS'), findsOneWidget);
    expect(find.text('0'), findsNWidgets(3));
    expect(find.text('queued'), findsOneWidget);
    expect(find.text('sent'), findsOneWidget);
    expect(find.text('failed'), findsOneWidget);
    expect(find.text('Nothing in the queue'), findsOneWidget);
    expect(find.text('Trailhead parking'), findsNothing);

    await tester.tap(find.text('Devices'));
    await tester.pumpAndSettle();

    expect(find.text('GARMIN CONNECT IQ'), findsOneWidget);
    expect(find.text('No Garmin devices'), findsOneWidget);
    expect(
      find.text('Refresh to authorize Garmin Connect IQ devices.'),
      findsOneWidget,
    );
    expect(find.text('Forerunner 965'), findsNothing);
    expect(find.text('Fenix 7'), findsNothing);
    expect(find.text('Venu 3'), findsNothing);

    await tester.tap(find.text('Settings'));
    await tester.pumpAndSettle();

    expect(find.text('WRISTLINK'), findsOneWidget);
    expect(find.text('Default watch'), findsOneWidget);
    expect(find.text('Choose target watch'), findsOneWidget);
    expect(find.text('Background sending'), findsOneWidget);
    expect(find.text('Retry when watch reconnects'), findsOneWidget);
    expect(find.text('Developer Tools'), findsNothing);
    expect(find.text('About WristLink'), findsOneWidget);
  });

  testWidgets('Devices refresh calls the native Garmin discovery channel', (
    tester,
  ) async {
    final calls = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(garminDevicesChannel, (call) async {
          calls.add(call.method);
          if (call.method == 'hydrateTransport') {
            return const <Object?>[];
          }
          return [
            {
              'id': 'native-test-watch',
              'name': 'Native Test Watch',
              'reachability': 'reachable',
              'companionInstallState': 'installed',
            },
          ];
        });

    await tester.pumpWidget(
      _testApp(discoveryGateway: MethodChannelGarminDeviceDiscoveryGateway()),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Devices'));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.refresh_rounded));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));

    expect(calls, ['hydrateTransport', 'discoverDevices']);
    expect(find.text('Native Test Watch'), findsOneWidget);
    expect(find.text('connected'), findsOneWidget);
  });

  for (final (label, platform, flavor, isWeb) in [
    ('Android prod', TargetPlatform.android, 'prod', false),
    ('iOS dev', TargetPlatform.iOS, 'dev', false),
    ('web dev', TargetPlatform.android, 'dev', true),
  ]) {
    testWidgets('Settings hides Developer Tools on $label', (tester) async {
      await tester.pumpWidget(
        _testApp(
          modeGateway: createGarminTransportModeGateway(
            platform: platform,
            flavor: flavor,
            isWeb: isWeb,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Settings'));
      await tester.pumpAndSettle();

      expect(find.text('Default watch'), findsOneWidget);
      expect(find.text('Developer Tools'), findsNothing);
    });
  }

  testWidgets(
    'Android dev simulator switch starts off and applies both modes',
    (tester) async {
      final gateway = _ControlledModeGateway(GarminConnectionMode.wireless);
      addTearDown(gateway.close);
      await _openDeveloperTools(tester, gateway);

      final tile = find.byType(SwitchListTile);
      SwitchListTile switchTile() => tester.widget<SwitchListTile>(tile);
      expect(tile, findsOneWidget);
      expect(switchTile().value, isFalse);
      expect(
        find.text('Connect to the Garmin simulator over ADB'),
        findsOneWidget,
      );
      expect(find.text('REACHABILITY'), findsNothing);
      expect(find.text('COMPANION APP'), findsNothing);

      await tester.tap(tile);
      await tester.pump();
      expect(gateway.requestedModes, [GarminConnectionMode.tethered]);
      expect(switchTile().onChanged, isNull);
      expect(find.text('Switching Garmin connection…'), findsOneWidget);
      gateway.finish(GarminConnectionMode.tethered);
      await tester.pumpAndSettle();
      expect(switchTile().value, isTrue);
      expect(switchTile().onChanged, isNotNull);

      await tester.tap(tile);
      await tester.pump();
      expect(gateway.requestedModes, [
        GarminConnectionMode.tethered,
        GarminConnectionMode.wireless,
      ]);
      expect(switchTile().onChanged, isNull);
      gateway.finish(GarminConnectionMode.wireless);
      await tester.pumpAndSettle();
      expect(switchTile().value, isFalse);
      expect(find.text('Switching Garmin connection…'), findsNothing);
    },
  );

  testWidgets('simulator switch reflects the saved selection', (tester) async {
    final gateway = _ControlledModeGateway(GarminConnectionMode.tethered);
    addTearDown(gateway.close);
    await _openDeveloperTools(tester, gateway);

    expect(
      tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
      isTrue,
    );
    expect(gateway.requestedModes, isEmpty);
  });

  testWidgets('simulator switch recovers from storage and SDK errors', (
    tester,
  ) async {
    final gateway = _ControlledModeGateway(GarminConnectionMode.wireless);
    addTearDown(gateway.close);
    await _openDeveloperTools(tester, gateway);

    final tile = find.byType(SwitchListTile);
    SwitchListTile switchTile() => tester.widget<SwitchListTile>(tile);
    await tester.tap(tile);
    gateway.finish(
      GarminConnectionMode.wireless,
      error: const GarminTransportError(
        GarminTransportErrorCode.storageFailure,
        'Could not save Garmin connection.',
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Could not save Garmin connection.'), findsOneWidget);
    expect(switchTile().value, isFalse);
    expect(switchTile().onChanged, isNotNull);

    await tester.tap(tile);
    gateway.finish(
      GarminConnectionMode.tethered,
      error: const GarminTransportError(
        GarminTransportErrorCode.sdkUnavailable,
        'Could not connect to the simulator.',
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Could not connect to the simulator.'), findsOneWidget);
    expect(switchTile().value, isTrue);
    expect(switchTile().onChanged, isNotNull);

    await tester.tap(tile);
    gateway.finish(GarminConnectionMode.wireless);
    await tester.pumpAndSettle();
    expect(find.text('Could not connect to the simulator.'), findsNothing);
    expect(switchTile().value, isFalse);
  });
}

Widget _testApp({
  DeviceSettingsStore? deviceSettingsStore,
  GarminTransportModeGateway? modeGateway,
  GarminDeviceDiscoveryGateway discoveryGateway =
      const FixedDeviceDiscoveryGateway([]),
}) {
  return WristLinkApp(
    deviceSettingsStore: deviceSettingsStore ?? InMemoryDeviceSettingsStore(),
    discoveryGateway: discoveryGateway,
    dependencies: WristLinkAppDependencies(
      transportModeGateway: modeGateway,
      sendQueueRepositoryFactory: () async => MemorySendQueueRepository(),
      sharedPointParser: const SharedPointParser(
        directParser: PointDraftParser(),
        shortLinkResolver: FixedShortLinkResolver(),
      ),
    ),
  );
}

Future<void> _openDeveloperTools(
  WidgetTester tester,
  GarminTransportModeGateway gateway,
) async {
  await tester.pumpWidget(_testApp(modeGateway: gateway));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Settings'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Developer Tools'));
  await tester.pumpAndSettle();
}

class _ControlledModeGateway extends FakeTransportModeGateway {
  _ControlledModeGateway(GarminConnectionMode mode)
    : super(
        GarminTransportState(
          session: (mode: mode, generation: 1),
          isTransitioning: false,
        ),
      );

  final requestedModes = <GarminConnectionMode>[];
  late Completer<GarminTransportState> _change;

  @override
  Future<GarminTransportState> setMode(GarminConnectionMode mode) {
    requestedModes.add(mode);
    _change = Completer<GarminTransportState>();
    emit(GarminTransportState(session: state.session, isTransitioning: true));
    return _change.future;
  }

  void finish(GarminConnectionMode mode, {GarminTransportError? error}) {
    final previous = state.session;
    emit(
      GarminTransportState(
        session: mode == previous.mode
            ? previous
            : (mode: mode, generation: previous.generation + 1),
        isTransitioning: false,
        error: error,
      ),
    );
    _change.complete(state);
  }
}
