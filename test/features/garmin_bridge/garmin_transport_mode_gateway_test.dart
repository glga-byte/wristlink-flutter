import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wristlink_flutter/app/platform/garmin_transport_mode_gateway_provider.dart';
import 'package:wristlink_flutter/features/devices/domain/garmin_device.dart';
import 'package:wristlink_flutter/features/devices/domain/garmin_transport.dart';
import 'package:wristlink_flutter/features/garmin_bridge/garmin_transport_mode_gateway.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const channel = MethodChannel('test/garmin_transport_mode');
  const eventChannel = EventChannel('test/garmin_transport_mode_events');
  const eventControl = MethodChannel('test/garmin_transport_mode_events');
  const codec = StandardMethodCodec();
  final deadline = DateTime.utc(2026, 12, 23, 12, 0, 30);

  late MethodChannelGarminTransportModeGateway gateway;

  setUp(() {
    gateway = MethodChannelGarminTransportModeGateway(
      channel: channel,
      eventChannel: eventChannel,
    );
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    messenger.setMockMethodCallHandler(eventControl, null);
  });

  test(
    'reads saved mode and requests transitions in both directions',
    () async {
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        if (call.method == 'getState') return _state('tethered', 4);
        final mode = (call.arguments as Map)['transportMode'] as String;
        return _state(mode, calls.length + 3);
      });

      final saved = await gateway.getState();
      expect(saved.session, _tethered);
      expect(saved.isTransitioning, isFalse);

      final wireless = await gateway.setMode(GarminConnectionMode.wireless);
      expect(wireless.session, (
        mode: GarminConnectionMode.wireless,
        generation: 5,
      ));
      final tethered = await gateway.setMode(GarminConnectionMode.tethered);
      expect(tethered.session, (
        mode: GarminConnectionMode.tethered,
        generation: 6,
      ));
      expect(calls.map((call) => call.method), [
        'getState',
        'setMode',
        'setMode',
      ]);
      expect(calls[1].arguments, {'transportMode': 'wireless'});
      expect(calls[2].arguments, {'transportMode': 'tethered'});
    },
  );

  test(
    'maps broadcast transition and selected mode with typed SDK failure',
    () async {
      final listening = Completer<void>();
      messenger.setMockMethodCallHandler(eventControl, (call) async {
        if (call.method == 'listen') listening.complete();
        return null;
      });
      final events = <GarminTransportState>[];
      final firstSubscription = gateway.stateUpdates.listen(events.add);
      final secondEvents = <GarminTransportState>[];
      final secondSubscription = gateway.stateUpdates.listen(secondEvents.add);
      await listening.future;

      await messenger.handlePlatformMessage(
        eventChannel.name,
        codec.encodeSuccessEnvelope(_state('wireless', 3, transitioning: true)),
        (_) {},
      );
      await messenger.handlePlatformMessage(
        eventChannel.name,
        codec.encodeSuccessEnvelope(
          _state(
            'tethered',
            4,
            error: {
              'code': 'sdkUnavailable',
              'message': 'Simulator transport failed.',
            },
          ),
        ),
        (_) {},
      );
      await pumpEventQueue();

      expect(events, hasLength(2));
      expect(
        secondEvents.map((event) => event.session),
        events.map((event) => event.session),
      );
      expect(events.first.isTransitioning, isTrue);
      expect(events.last.session, _tethered);
      expect(events.last.isTransitioning, isFalse);
      expect(events.last.error?.code, GarminTransportErrorCode.sdkUnavailable);
      expect(events.last.error?.message, 'Simulator transport failed.');

      await firstSubscription.cancel();
      await secondSubscription.cancel();
    },
  );

  test(
    'maps malformed state and native channel errors to typed failures',
    () async {
      for (final invalid in <Object?>[
        null,
        _state('emulator', 4),
        _state('wireless', -1),
        {'transportMode': 'wireless', 'sessionGeneration': 3},
        {
          ..._state('wireless', 3),
          'error': {'code': 'storageFailure'},
        },
      ]) {
        messenger.setMockMethodCallHandler(channel, (_) async => invalid);
        await expectLater(
          gateway.getState(),
          throwsA(_error(GarminTransportErrorCode.invalidPayload)),
        );
      }

      for (final entry in <String, GarminTransportErrorCode>{
        'storageFailure': GarminTransportErrorCode.storageFailure,
        'transitionInProgress': GarminTransportErrorCode.transitionInProgress,
        'garminConnectMissing': GarminTransportErrorCode.garminConnectMissing,
        'timeout': GarminTransportErrorCode.timeout,
        'unsupportedPlatform': GarminTransportErrorCode.unsupportedPlatform,
        'sdkUnavailable': GarminTransportErrorCode.sdkUnavailable,
        'unrecognized': GarminTransportErrorCode.nativeFailure,
      }.entries) {
        messenger.setMockMethodCallHandler(channel, (_) async {
          throw PlatformException(code: entry.key, message: 'native failure');
        });
        await expectLater(
          gateway.setMode(GarminConnectionMode.tethered),
          throwsA(_error(entry.value)),
        );
      }
      messenger.setMockMethodCallHandler(channel, null);
      await expectLater(
        gateway.getState(),
        throwsA(_error(GarminTransportErrorCode.sdkUnavailable)),
      );
    },
  );

  test(
    'session-scoped admission token follows the durable attempt deadline',
    () async {
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return switch (call.method) {
          'acquireAdmission' => 'lease-1',
          'updateAdmissionDeadline' => true,
          'releaseAdmission' => calls.length == 3,
          _ => null,
        };
      });

      final admission = await gateway.acquireAdmission(
        deviceId: const GarminDeviceId('tethered:12345'),
        session: _tethered,
        messageId: 'message-1',
        deadline: deadline,
      );
      expect(admission?.session, _tethered);
      expect(admission?.deviceId, const GarminDeviceId('tethered:12345'));
      expect(admission?.messageId, 'message-1');
      expect(admission?.token, 'lease-1');
      expect(calls.single.arguments, {
        'transportMode': 'tethered',
        'sessionGeneration': 4,
        'deviceId': '12345',
        'messageId': 'message-1',
        'deadlineEpochMillis': deadline.millisecondsSinceEpoch,
      });

      final acknowledgementDeadline = deadline.add(const Duration(seconds: 10));
      expect(
        await gateway.updateAdmissionDeadline(
          admission!,
          acknowledgementDeadline,
        ),
        isTrue,
      );
      expect(calls.last.arguments, {
        'transportMode': 'tethered',
        'sessionGeneration': 4,
        'token': 'lease-1',
        'deadlineEpochMillis': acknowledgementDeadline.millisecondsSinceEpoch,
      });
      expect(await gateway.releaseAdmission(admission), isTrue);
      expect(await gateway.releaseAdmission(admission), isFalse);
      expect(calls.last.arguments, {
        'transportMode': 'tethered',
        'sessionGeneration': 4,
        'token': 'lease-1',
      });
    },
  );

  test('denied or mismatched admission leaves no token', () async {
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return null;
    });

    Future<GarminTransportAdmission?> acquire(String id) =>
        gateway.acquireAdmission(
          deviceId: GarminDeviceId(id),
          session: _tethered,
          messageId: 'message-1',
          deadline: deadline,
        );

    expect(await acquire('physical:12345'), isNull);
    await expectLater(
      acquire('emulator:12345'),
      throwsA(_error(GarminTransportErrorCode.invalidDeviceId)),
    );
    expect(calls, isEmpty);
    expect(await acquire('tethered:12345'), isNull);
    expect(calls, hasLength(1));

    for (final malformed in ['', 42]) {
      messenger.setMockMethodCallHandler(channel, (_) async => malformed);
      await expectLater(
        acquire('tethered:12345'),
        throwsA(_error(GarminTransportErrorCode.invalidPayload)),
      );
    }
  });

  test('only actual Android DEV flavor enables the gateway', () async {
    expect(
      createGarminTransportModeGateway(
        flavor: 'dev',
        platform: TargetPlatform.android,
        isWeb: false,
      ).isSupported,
      isTrue,
    );
    for (final (flavor, platform, isWeb) in [
      ('prod', TargetPlatform.android, false),
      (null, TargetPlatform.android, false),
      ('dev', TargetPlatform.iOS, false),
      ('dev', TargetPlatform.macOS, false),
      ('dev', TargetPlatform.android, true),
    ]) {
      final unsupported = createGarminTransportModeGateway(
        flavor: flavor,
        platform: platform,
        isWeb: isWeb,
      );
      expect(unsupported.isSupported, isFalse);
      await expectLater(unsupported.stateUpdates, emitsDone);
      await expectLater(
        unsupported.getState(),
        throwsA(_error(GarminTransportErrorCode.unsupportedPlatform)),
      );
      await expectLater(
        unsupported.setMode(GarminConnectionMode.tethered),
        throwsA(_error(GarminTransportErrorCode.unsupportedPlatform)),
      );
      await expectLater(
        unsupported.acquireAdmission(
          deviceId: const GarminDeviceId('tethered:12345'),
          session: _tethered,
          messageId: 'message-1',
          deadline: deadline,
        ),
        throwsA(_error(GarminTransportErrorCode.unsupportedPlatform)),
      );
      const GarminTransportAdmission admission = (
        session: _tethered,
        deviceId: GarminDeviceId('tethered:12345'),
        messageId: 'message-1',
        token: 'lease-1',
      );
      await expectLater(
        unsupported.updateAdmissionDeadline(admission, deadline),
        throwsA(_error(GarminTransportErrorCode.unsupportedPlatform)),
      );
      await expectLater(
        unsupported.releaseAdmission(admission),
        throwsA(_error(GarminTransportErrorCode.unsupportedPlatform)),
      );
    }
  });
}

const GarminTransportSession _tethered = (
  mode: GarminConnectionMode.tethered,
  generation: 4,
);

Map<String, Object?> _state(
  String mode,
  int generation, {
  bool transitioning = false,
  Map<String, Object?>? error,
}) => {
  'transportMode': mode,
  'sessionGeneration': generation,
  'isTransitioning': transitioning,
  'error': ?error,
};

Matcher _error(GarminTransportErrorCode code) =>
    isA<GarminTransportError>().having((error) => error.code, 'code', code);
