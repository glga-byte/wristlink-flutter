import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:wristlink_flutter/features/devices/data/in_memory_device_settings_store.dart';
import 'package:wristlink_flutter/features/devices/data/local_device_directory.dart';
import 'package:wristlink_flutter/features/devices/domain/device_directory.dart';
import 'package:wristlink_flutter/features/devices/domain/garmin_device.dart';
import 'package:wristlink_flutter/features/devices/domain/garmin_transport.dart';
import 'package:wristlink_flutter/features/devices/test_fixtures/device_fixtures.dart';
import 'package:wristlink_flutter/features/garmin_bridge/garmin_device_discovery_gateway.dart';
import 'package:wristlink_flutter/features/garmin_bridge/garmin_transport_mode_gateway.dart';

import '../../support/device_directory_fakes.dart';

void main() {
  group('LocalDeviceDirectory', () {
    test(
      'composes physical devices and resolves ready default target',
      () async {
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

        expect(directory.devices, hasLength(3));
        expect(directory.defaultDeviceId, fixtureReadyDevice.id);
        expect(directory.resolveSendTarget(), isA<SendTargetUnavailable>());
        await directory.hydrateTransport();
        expect(directory.resolveSendTarget(), isA<SendTargetReady>());
      },
    );

    test('preserves stale physical default but does not resolve it', () async {
      final directory = LocalDeviceDirectory(
        store: InMemoryDeviceSettingsStore(
          defaultDeviceId: const GarminDeviceId('physical:missing'),
          authorizedDevices: const [fixtureReadyDevice],
        ),
      );

      await directory.load();

      expect(
        directory.resolveSendTarget(),
        isA<SendTargetUnavailable>().having(
          (result) => result.reason,
          'reason',
          SendTargetUnavailableReason.defaultDeviceMissing,
        ),
      );
    });

    test('returns no-devices reason when directory is empty', () async {
      final directory = LocalDeviceDirectory(
        store: InMemoryDeviceSettingsStore(authorizedDevices: const []),
      );

      await directory.load();

      expect(directory.devices, isEmpty);
      expect(
        directory.emptyReason,
        DeviceDirectoryEmptyReason.noAuthorizedDevices,
      );
      expect(
        directory.resolveSendTarget(),
        isA<SendTargetUnavailable>().having(
          (result) => result.reason,
          'reason',
          SendTargetUnavailableReason.noDevices,
        ),
      );
    });

    test(
      'refresh replaces authorized devices and keeps previous list on error',
      () async {
        final store = InMemoryDeviceSettingsStore(
          defaultDeviceId: fixtureReadyDevice.id,
          authorizedDevices: const [fixtureReadyDevice],
        );
        final gateway = _SequenceGateway([
          const [fixtureSetupDevice],
          const GarminDiscoveryError(
            GarminDiscoveryErrorCode.garminConnectMissing,
            'Garmin Connect missing',
          ),
        ]);
        final directory = LocalDeviceDirectory(
          store: store,
          discoveryGateway: gateway,
        );

        await directory.load();

        final success = await directory.refreshDevices();
        expect(success, isA<DeviceRefreshSuccess>());
        expect(directory.devices.single.id, fixtureSetupDevice.id);
        expect(
          (await store.readAuthorizedDevices()).single.id,
          fixtureSetupDevice.id,
        );

        final failure = await directory.refreshDevices();
        expect(failure, isA<DeviceRefreshFailure>());
        expect(directory.devices.single.id, fixtureSetupDevice.id);
      },
    );

    test('refresh timeout uses cached devices when available', () async {
      final directory = LocalDeviceDirectory(
        store: InMemoryDeviceSettingsStore(
          defaultDeviceId: fixtureReadyDevice.id,
          authorizedDevices: const [fixtureReadyDevice],
        ),
        discoveryGateway: _SequenceGateway([
          const GarminDiscoveryError(
            GarminDiscoveryErrorCode.timeout,
            'Timed out',
          ),
        ]),
      );

      await directory.load();

      final result = await directory.refreshDevices();

      expect(result, isA<DeviceRefreshSuccess>());
      expect(directory.devices.single.id, fixtureReadyDevice.id);
      expect(directory.lastRefreshError, isNull);
    });

    test('refresh always calls native discovery', () async {
      final gateway = _CountingGateway(devices: const [fixtureReadyDevice]);
      final directory = LocalDeviceDirectory(
        store: InMemoryDeviceSettingsStore(),
        discoveryGateway: gateway,
      );

      await directory.load();

      final result = await directory.refreshDevices();

      expect(result, isA<DeviceRefreshSuccess>());
      expect(gateway.discoveryCallCount, 1);
      expect(directory.devices.single.id, fixtureReadyDevice.id);
    });

    test('native status updates refresh cached physical devices', () async {
      final gateway = _EventGateway();
      final store = InMemoryDeviceSettingsStore(
        defaultDeviceId: fixtureOfflineDevice.id,
        authorizedDevices: const [fixtureOfflineDevice],
      );
      final directory = LocalDeviceDirectory(
        store: store,
        discoveryGateway: gateway,
      );

      await directory.load();
      expect(directory.resolveSendTarget(), isA<SendTargetUnavailable>());

      gateway.add(
        fixtureOfflineDevice.copyWith(
          reachability: DeviceReachability.reachable,
          companionInstallState: CompanionInstallState.installed,
        ),
      );
      await Future<void>.delayed(Duration.zero);

      expect(
        directory.devices.single.reachability,
        DeviceReachability.reachable,
      );
      expect(directory.devices.single.isDefault, isTrue);
      expect(directory.resolveSendTarget(), isA<SendTargetReady>());
      expect(
        (await store.readAuthorizedDevices()).single.reachability,
        DeviceReachability.reachable,
      );

      await gateway.close();
      directory.dispose();
    });

    test('ignores non-physical native status updates', () async {
      final gateway = _EventGateway();
      final directory = LocalDeviceDirectory(
        store: InMemoryDeviceSettingsStore(
          defaultDeviceId: fixtureOfflineDevice.id,
          authorizedDevices: const [fixtureOfflineDevice],
        ),
        discoveryGateway: gateway,
      );

      await directory.load();

      gateway.add(
        const GarminDevice(
          id: GarminDeviceId('emulator:event'),
          name: 'Ignored emulator event',
          reachability: DeviceReachability.reachable,
          companionInstallState: CompanionInstallState.installed,
        ),
      );
      await Future<void>.delayed(Duration.zero);

      expect(directory.devices.single.reachability, DeviceReachability.unknown);

      await gateway.close();
      directory.dispose();
    });

    test(
      'refresh maps unexpected gateway failures to typed failures',
      () async {
        final directory = LocalDeviceDirectory(
          store: InMemoryDeviceSettingsStore(authorizedDevices: const []),
          discoveryGateway: const _UnexpectedErrorGateway(),
        );

        await directory.load();

        final result = await directory.refreshDevices();

        expect(
          result,
          isA<DeviceRefreshFailure>().having(
            (failure) => failure.error.code,
            'code',
            GarminDiscoveryErrorCode.nativeFailure,
          ),
        );
        expect(
          directory.lastRefreshError?.code,
          GarminDiscoveryErrorCode.nativeFailure,
        );
      },
    );

    test('ignores non-physical default selections', () async {
      final store = InMemoryDeviceSettingsStore(
        defaultDeviceId: fixtureReadyDevice.id,
        authorizedDevices: const [fixtureReadyDevice],
      );
      final directory = LocalDeviceDirectory(store: store);

      await directory.load();
      await directory.setDefaultDevice(const GarminDeviceId('emulator:test'));

      expect(directory.defaultDeviceId, fixtureReadyDevice.id);
      expect(await store.readDefaultDeviceId(), fixtureReadyDevice.id);
    });

    test(
      'keeps persisted devices known but non-ready until hydration completes',
      () async {
        final gateway = _ControllableHydrationGateway();
        final directory = LocalDeviceDirectory(
          store: InMemoryDeviceSettingsStore(
            defaultDeviceId: fixtureReadyDevice.id,
            authorizedDevices: const [fixtureReadyDevice],
          ),
          discoveryGateway: gateway,
        );
        await directory.load();

        final hydration = directory.hydrateTransport();

        expect(directory.devices.single.id, fixtureReadyDevice.id);
        expect(
          directory.devices.single.reachability,
          DeviceReachability.unknown,
        );
        expect(directory.resolveSendTarget(), isA<SendTargetUnavailable>());

        gateway.complete(const [fixtureReadyDevice]);
        expect(await hydration, isA<DeviceRefreshSuccess>());
        expect(directory.resolveSendTarget(), isA<SendTargetReady>());
      },
    );

    test(
      'unavailable hydration leaves persisted work non-send-ready',
      () async {
        final store = InMemoryDeviceSettingsStore(
          defaultDeviceId: fixtureReadyDevice.id,
          authorizedDevices: const [fixtureReadyDevice],
        );
        final directory = LocalDeviceDirectory(
          store: store,
          discoveryGateway: const _UnavailableHydrationGateway(),
        );
        await directory.load();

        final result = await directory.hydrateTransport();

        expect(
          result,
          isA<DeviceRefreshFailure>().having(
            (failure) => failure.error.code,
            'code',
            GarminDiscoveryErrorCode.sdkUnavailable,
          ),
        );
        expect(directory.devices.single.id, fixtureReadyDevice.id);
        expect(
          directory.devices.single.reachability,
          DeviceReachability.unknown,
        );
        expect(directory.resolveSendTarget(), isA<SendTargetUnavailable>());
        expect(
          (await store.readAuthorizedDevices()).single.reachability,
          DeviceReachability.reachable,
        );
      },
    );

    test(
      'restores persisted tethered selection before hydration, preserves physical storage and projects the simulator',
      () async {
        final mode = FakeTransportModeGateway(
          _state(GarminConnectionMode.tethered, 0),
        );
        final discovery = _ModeDiscoveryGateway(mode);
        final store = InMemoryDeviceSettingsStore(
          defaultDeviceId: fixtureReadyDevice.id,
          authorizedDevices: const [fixtureReadyDevice, fixtureSetupDevice],
        );
        final directory = LocalDeviceDirectory(
          store: store,
          discoveryGateway: discovery,
          transportModeGateway: mode,
        );
        addTearDown(() async {
          directory.dispose();
          await mode.close();
          await discovery.close();
        });

        await directory.load();
        expect(directory.transportMode, GarminConnectionMode.tethered);
        expect(directory.devices, isEmpty);
        expect(directory.defaultDeviceId, isNull);
        expect(
          directory.emptyReason,
          DeviceDirectoryEmptyReason.simulatorUnavailable,
        );
        expect(discovery.hydrationCalls, 0);

        expect(await directory.hydrateTransport(), isA<DeviceRefreshSuccess>());
        expect(directory.devices.single.id, _simulatorId);
        expect(directory.devices.single.isDefault, isTrue);
        expect(directory.defaultDeviceId, _simulatorId);
        expect(directory.resolveSendTarget(), isA<SendTargetReady>());
        expect(discovery.hydrationModes, [GarminConnectionMode.tethered]);
        await directory.setDefaultDevice(_simulatorId);
        await directory.setDefaultDevice(fixtureSetupDevice.id);
        expect(await store.readDefaultDeviceId(), fixtureReadyDevice.id);
        expect(await store.readAuthorizedDevices(), [
          fixtureReadyDevice,
          fixtureSetupDevice,
        ]);
      },
    );

    test(
      'switches immediately in both directions and ignores old-session responses and callbacks',
      () async {
        final mode = FakeTransportModeGateway(
          _state(GarminConnectionMode.wireless, 0),
        );
        final discovery = _ModeDiscoveryGateway(mode);
        final store = InMemoryDeviceSettingsStore(
          defaultDeviceId: fixtureReadyDevice.id,
          authorizedDevices: const [fixtureReadyDevice],
        );
        final directory = LocalDeviceDirectory(
          store: store,
          discoveryGateway: discovery,
          transportModeGateway: mode,
        );
        addTearDown(() async {
          directory.dispose();
          await mode.close();
          await discovery.close();
        });
        await directory.load();
        await directory.hydrateTransport();
        expect(directory.resolveSendTarget(), isA<SendTargetReady>());

        final delayedRefresh = Completer<List<GarminDevice>>();
        discovery.nextDiscovery = delayedRefresh.future;
        final refresh = directory.refreshDevices();
        await pumpEventQueue();

        mode.emit(
          _state(GarminConnectionMode.wireless, 0, transitioning: true),
        );
        expect(directory.isTransportTransitioning, isTrue);
        expect(directory.resolveSendTarget(), isA<SendTargetUnavailable>());
        discovery.emit(_physicalDevice(0));
        expect(directory.resolveSendTarget(), isA<SendTargetUnavailable>());

        mode.emit(
          _state(GarminConnectionMode.tethered, 1, transitioning: true),
        );
        mode.emit(_state(GarminConnectionMode.tethered, 1));
        expect(directory.transportMode, GarminConnectionMode.tethered);
        delayedRefresh.complete([_physicalDevice(0)]);
        expect(await refresh, isA<DeviceRefreshFailure>());
        expect(discovery.discoveryCalls, 1);
        await pumpEventQueue();
        expect(directory.defaultDeviceId, _simulatorId);
        expect(directory.resolveSendTarget(), isA<SendTargetReady>());

        discovery.emit(_simulator(1, ready: false));
        expect(directory.resolveSendTarget(), isA<SendTargetUnavailable>());
        discovery.emit(_simulator(0));
        expect(directory.resolveSendTarget(), isA<SendTargetUnavailable>());
        discovery.emit(_physicalDevice(0));
        expect(directory.devices.single.id, _simulatorId);
        discovery.emit(_simulator(1));
        expect(directory.resolveSendTarget(), isA<SendTargetReady>());

        discovery.nextDiscovery = Future.value([_simulator(1, ready: false)]);
        expect(await directory.refreshDevices(), isA<DeviceRefreshSuccess>());
        expect(directory.resolveSendTarget(), isA<SendTargetUnavailable>());
        expect(await store.readAuthorizedDevices(), [fixtureReadyDevice]);

        mode.emit(
          _state(GarminConnectionMode.tethered, 1, transitioning: true),
        );
        mode.emit(_state(GarminConnectionMode.wireless, 2));
        expect(directory.defaultDeviceId, fixtureReadyDevice.id);
        expect(directory.resolveSendTarget(), isA<SendTargetUnavailable>());
        await pumpEventQueue();
        expect(directory.resolveSendTarget(), isA<SendTargetReady>());
        discovery.emit(_simulator(1));
        expect(directory.devices.single.id, fixtureReadyDevice.id);
        expect(directory.devices.single.transportSession, (
          mode: GarminConnectionMode.wireless,
          generation: 2,
        ));
        expect(await store.readDefaultDeviceId(), fixtureReadyDevice.id);
      },
    );

    test(
      'retains mode selection after initialization failure and recovers via refresh',
      () async {
        final mode = FakeTransportModeGateway(
          _state(GarminConnectionMode.tethered, 4),
        );
        final discovery = _ModeDiscoveryGateway(mode);
        final directory = LocalDeviceDirectory(
          store: InMemoryDeviceSettingsStore(),
          discoveryGateway: discovery,
          transportModeGateway: mode,
        );
        addTearDown(() async {
          directory.dispose();
          await mode.close();
          await discovery.close();
        });
        await directory.load();
        await directory.hydrateTransport();
        mode.emit(
          _state(GarminConnectionMode.tethered, 4, transitioning: true),
        );
        mode.emit(
          GarminTransportState(
            session: (mode: GarminConnectionMode.tethered, generation: 5),
            isTransitioning: false,
            error: const GarminTransportError(
              GarminTransportErrorCode.sdkUnavailable,
              'Simulator failed.',
            ),
          ),
        );
        expect(directory.transportMode, GarminConnectionMode.tethered);
        expect(directory.resolveSendTarget(), isA<SendTargetUnavailable>());
        expect(
          directory.lastRefreshError?.code,
          GarminDiscoveryErrorCode.sdkUnavailable,
        );
        await pumpEventQueue();
        expect(discovery.hydrationCalls, 1);
        expect(await directory.refreshDevices(), isA<DeviceRefreshSuccess>());
        expect(directory.resolveSendTarget(), isA<SendTargetReady>());
        expect(directory.lastRefreshError, isNull);
      },
    );

    test(
      'retries a same-session superseded hydration once and exposes exhausted queries',
      () async {
        final mode = FakeTransportModeGateway(
          _state(GarminConnectionMode.tethered, 0),
        );
        final discovery = _ModeDiscoveryGateway(mode)..supersededHydrations = 1;
        final directory = LocalDeviceDirectory(
          store: InMemoryDeviceSettingsStore(),
          discoveryGateway: discovery,
          transportModeGateway: mode,
        );
        addTearDown(() async {
          directory.dispose();
          await mode.close();
          await discovery.close();
        });
        await directory.load();
        expect(await directory.hydrateTransport(), isA<DeviceRefreshSuccess>());
        expect(discovery.hydrationCalls, 2);
        expect(directory.resolveSendTarget(), isA<SendTargetReady>());

        discovery.supersededHydrations = 2;
        expect(
          await directory.hydrateTransport(),
          isA<DeviceRefreshFailure>().having(
            (result) => result.error.code,
            'code',
            GarminDiscoveryErrorCode.querySuperseded,
          ),
        );
        expect(discovery.hydrationCalls, 4);
        expect(directory.resolveSendTarget(), isA<SendTargetUnavailable>());
      },
    );

    test(
      'does not retry a native query superseded by a retired session',
      () async {
        final mode = FakeTransportModeGateway(
          _state(GarminConnectionMode.wireless, 0),
        );
        final discovery = _ModeDiscoveryGateway(mode);
        final delayedRefresh = Completer<List<GarminDevice>>();
        discovery.nextDiscovery = delayedRefresh.future;
        final directory = LocalDeviceDirectory(
          store: InMemoryDeviceSettingsStore(),
          discoveryGateway: discovery,
          transportModeGateway: mode,
        );
        addTearDown(() async {
          directory.dispose();
          await mode.close();
          await discovery.close();
        });
        await directory.load();
        final refresh = directory.refreshDevices();
        await pumpEventQueue();
        mode.emit(
          _state(GarminConnectionMode.wireless, 0, transitioning: true),
        );
        mode.emit(_state(GarminConnectionMode.tethered, 1));
        delayedRefresh.completeError(
          const GarminDiscoveryError(
            GarminDiscoveryErrorCode.querySuperseded,
            'Query superseded.',
          ),
        );
        expect(await refresh, isA<DeviceRefreshFailure>());
        await pumpEventQueue();
        expect(discovery.discoveryCalls, 1);
        expect(directory.defaultDeviceId, _simulatorId);
        expect(directory.resolveSendTarget(), isA<SendTargetReady>());
      },
    );
  });
}

const _simulatorId = GarminDeviceId('tethered:12345');

GarminTransportState _state(
  GarminConnectionMode mode,
  int generation, {
  bool transitioning = false,
}) => GarminTransportState(
  session: (mode: mode, generation: generation),
  isTransitioning: transitioning,
);

GarminDevice _physicalDevice(int generation) =>
    fixtureReadyDevice.copyWith(sessionGeneration: generation);

GarminDevice _simulator(int generation, {bool ready = true}) => GarminDevice(
  id: _simulatorId,
  name: 'Simulator',
  reachability: ready
      ? DeviceReachability.reachable
      : DeviceReachability.offline,
  companionInstallState: CompanionInstallState.unknown,
  transportMode: GarminConnectionMode.tethered,
  sessionGeneration: generation,
  transportEndpointReady: ready,
);

class _ModeDiscoveryGateway implements GarminDeviceDiscoveryGateway {
  _ModeDiscoveryGateway(this.mode);
  final FakeTransportModeGateway mode;
  final _updates = StreamController<GarminDevice>.broadcast(sync: true);
  final hydrationModes = <GarminConnectionMode>[];
  int get hydrationCalls => hydrationModes.length;
  Future<List<GarminDevice>>? nextDiscovery;
  int discoveryCalls = 0;
  int supersededHydrations = 0;

  @override
  Stream<GarminDevice> get deviceUpdates => _updates.stream;

  @override
  Future<List<GarminDevice>> discoverDevices() async {
    discoveryCalls++;
    final pending = nextDiscovery;
    nextDiscovery = null;
    return pending ?? Future.value(_currentDevices());
  }

  @override
  Future<List<GarminDevice>> hydrateTransport(
    List<GarminDevice> authorizedDevices,
  ) async {
    hydrationModes.add(mode.state.session.mode);
    if (supersededHydrations > 0) {
      supersededHydrations--;
      throw const GarminDiscoveryError(
        GarminDiscoveryErrorCode.querySuperseded,
        'Query superseded.',
      );
    }
    return _currentDevices();
  }

  List<GarminDevice> _currentDevices() =>
      mode.state.session.mode == GarminConnectionMode.tethered
      ? [_simulator(mode.state.session.generation)]
      : [_physicalDevice(mode.state.session.generation)];

  void emit(GarminDevice device) => _updates.add(device);
  Future<void> close() => _updates.close();
}

class _ControllableHydrationGateway implements GarminDeviceDiscoveryGateway {
  final _hydration = Completer<List<GarminDevice>>();

  @override
  Stream<GarminDevice> get deviceUpdates => const Stream<GarminDevice>.empty();

  @override
  Future<List<GarminDevice>> discoverDevices() async => const [];

  @override
  Future<List<GarminDevice>> hydrateTransport(
    List<GarminDevice> authorizedDevices,
  ) => _hydration.future;

  void complete(List<GarminDevice> devices) => _hydration.complete(devices);
}

class _UnavailableHydrationGateway implements GarminDeviceDiscoveryGateway {
  const _UnavailableHydrationGateway();

  @override
  Stream<GarminDevice> get deviceUpdates => const Stream<GarminDevice>.empty();

  @override
  Future<List<GarminDevice>> discoverDevices() async => const [];

  @override
  Future<List<GarminDevice>> hydrateTransport(
    List<GarminDevice> authorizedDevices,
  ) async {
    throw const GarminDiscoveryError(
      GarminDiscoveryErrorCode.sdkUnavailable,
      'Transport unavailable',
    );
  }
}

class _SequenceGateway implements GarminDeviceDiscoveryGateway {
  _SequenceGateway(this.results);

  final List<Object> results;
  var _index = 0;

  @override
  Stream<GarminDevice> get deviceUpdates => const Stream<GarminDevice>.empty();

  @override
  Future<List<GarminDevice>> discoverDevices() async {
    final result = results[_index++];
    if (result is GarminDiscoveryError) {
      throw result;
    }
    return result as List<GarminDevice>;
  }

  @override
  Future<List<GarminDevice>> hydrateTransport(
    List<GarminDevice> authorizedDevices,
  ) async => authorizedDevices;
}

class _CountingGateway implements GarminDeviceDiscoveryGateway {
  _CountingGateway({required this.devices});

  final List<GarminDevice> devices;
  var discoveryCallCount = 0;

  @override
  Stream<GarminDevice> get deviceUpdates => const Stream<GarminDevice>.empty();

  @override
  Future<List<GarminDevice>> discoverDevices() async {
    discoveryCallCount += 1;
    return devices;
  }

  @override
  Future<List<GarminDevice>> hydrateTransport(
    List<GarminDevice> authorizedDevices,
  ) async => authorizedDevices;
}

class _UnexpectedErrorGateway implements GarminDeviceDiscoveryGateway {
  const _UnexpectedErrorGateway();

  @override
  Stream<GarminDevice> get deviceUpdates => const Stream<GarminDevice>.empty();

  @override
  Future<List<GarminDevice>> discoverDevices() async {
    throw StateError('stuck native refresh');
  }

  @override
  Future<List<GarminDevice>> hydrateTransport(
    List<GarminDevice> authorizedDevices,
  ) async => authorizedDevices;
}

class _EventGateway implements GarminDeviceDiscoveryGateway {
  final _controller = StreamController<GarminDevice>.broadcast();

  @override
  Stream<GarminDevice> get deviceUpdates => _controller.stream;

  @override
  Future<List<GarminDevice>> discoverDevices() async {
    return const <GarminDevice>[];
  }

  @override
  Future<List<GarminDevice>> hydrateTransport(
    List<GarminDevice> authorizedDevices,
  ) async => authorizedDevices;

  void add(GarminDevice device) {
    _controller.add(device);
  }

  Future<void> close() {
    return _controller.close();
  }
}
