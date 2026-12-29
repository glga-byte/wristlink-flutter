import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../garmin_bridge/garmin_device_discovery_gateway.dart';
import '../../garmin_bridge/garmin_transport_mode_gateway.dart';
import '../domain/device_directory.dart';
import '../domain/garmin_device.dart';
import '../domain/garmin_transport.dart';
import 'device_send_target_resolution.dart';
import 'device_settings_store.dart';

class LocalDeviceDirectory extends ChangeNotifier
    implements DeviceDirectoryController {
  LocalDeviceDirectory({
    required DeviceSettingsStore store,
    GarminDeviceDiscoveryGateway discoveryGateway =
        const UnsupportedGarminDeviceDiscoveryGateway(),
    GarminTransportModeGateway transportModeGateway =
        const UnsupportedGarminTransportModeGateway(),
  }) : _store = store,
       _discoveryGateway = discoveryGateway,
       _transportModeGateway = transportModeGateway;

  final DeviceSettingsStore _store;
  final GarminDeviceDiscoveryGateway _discoveryGateway;
  final GarminTransportModeGateway _transportModeGateway;
  StreamSubscription<GarminDevice>? _deviceUpdateSubscription;
  StreamSubscription<GarminTransportState>? _modeSubscription;

  // The persisted physical descriptors and their live transport evidence have
  // separate lifetimes. Simulator devices never enter the physical cache.
  GarminDeviceId? _physicalDefaultDeviceId;
  List<GarminDevice> _physicalDescriptors = const [];
  final Map<GarminDeviceId, GarminDevice> _physicalLiveDevices = {};
  List<GarminDevice> _simulatorDevices = const [];
  GarminTransportState? _transportState;
  bool _transportStateAvailable = false;
  GarminDiscoveryError? _lastRefreshError;
  int _projectionRevision = 0;
  int _requestRevision = 0;
  int _modeEventRevision = 0;
  bool _loaded = false;
  bool _disposed = false;
  Future<DeviceRefreshResult>? _activeHydration;
  Future<DeviceRefreshResult>? _activeRefresh;
  Future<void> _physicalWrites = Future<void>.value();

  @override
  GarminConnectionMode get transportMode =>
      _transportState?.session.mode ?? GarminConnectionMode.wireless;

  @override
  bool get isTransportTransitioning =>
      _transportState?.isTransitioning ?? false;

  @override
  GarminDeviceId? get defaultDeviceId =>
      transportMode == GarminConnectionMode.tethered
      ? _simulatorDevices.firstOrNull?.id
      : _physicalDefaultDeviceId;

  @override
  List<GarminDevice> get devices {
    final current = transportMode == GarminConnectionMode.tethered
        ? _simulatorDevices
        : _physicalDescriptors.map(
            (descriptor) =>
                _physicalLiveDevices[descriptor.id] ?? _unavailable(descriptor),
          );
    return List.unmodifiable(
      current.map(
        (device) => device.copyWith(isDefault: device.id == defaultDeviceId),
      ),
    );
  }

  @override
  GarminDiscoveryError? get lastRefreshError => _lastRefreshError;

  @override
  DeviceDirectoryEmptyReason? get emptyReason {
    if (devices.isNotEmpty) return null;
    if (transportMode == GarminConnectionMode.tethered) {
      return DeviceDirectoryEmptyReason.simulatorUnavailable;
    }
    return _lastRefreshError?.code ==
            GarminDiscoveryErrorCode.unsupportedPlatform
        ? DeviceDirectoryEmptyReason.unsupportedPlatform
        : DeviceDirectoryEmptyReason.noAuthorizedDevices;
  }

  Future<void> load() async {
    if (_loaded || _disposed) return;
    final defaultId = await _store.readDefaultDeviceId();
    _physicalDefaultDeviceId =
        defaultId != null && _isPhysicalDeviceId(defaultId) ? defaultId : null;
    _physicalDescriptors = (await _store.readAuthorizedDevices())
        .where(_isPhysicalDevice)
        .toList(growable: false);
    if (_disposed) return;

    if (_transportModeGateway.isSupported) {
      _modeSubscription = _transportModeGateway.stateUpdates.listen(
        (state) {
          _modeEventRevision++;
          _applyTransportState(state);
        },
        onError: (Object error) {
          _modeEventRevision++;
          _applyTransportStateError(error);
        },
      );
      await _readTransportState();
    }
    if (_disposed) return;
    _deviceUpdateSubscription = _discoveryGateway.deviceUpdates.listen(
      _applyNativeDeviceUpdate,
      onError: (Object error) {
        if (_disposed) return;
        _lastRefreshError = _discoveryError(error);
        notifyListeners();
      },
    );
    _loaded = true;
    notifyListeners();
  }

  @override
  Future<DeviceRefreshResult> hydrateTransport() {
    return _activeHydration ??= _runHydration().whenComplete(() {
      _activeHydration = null;
    });
  }

  Future<DeviceRefreshResult> _runHydration() async {
    if (_transportModeGateway.isSupported) await _readTransportState();
    if (!_canQuery) return _queryUnavailable();
    final projection = _projectionRevision;
    final request = ++_requestRevision;
    // Hydration uses only physical descriptors, including on iOS. Android
    // tethered discovery obtains the real simulator from the native SDK.
    final authorized = List<GarminDevice>.of(_physicalDescriptors);
    _invalidateActiveReadiness();
    notifyListeners();

    try {
      final hydrated = await _queryWithSupersededRetry(
        () => _discoveryGateway.hydrateTransport(authorized),
        projection,
        request,
      );
      if (!_isCurrentRequest(projection, request)) return _superseded();
      if (_transportModeGateway.isSupported &&
          hydrated.any((device) => !_acceptsDevice(device))) {
        return _superseded();
      }
      final current = hydrated.where(_acceptsDevice).toList(growable: false);
      if (transportMode == GarminConnectionMode.tethered) {
        _simulatorDevices = current;
      } else {
        _physicalLiveDevices.addEntries(
          current.map((device) => MapEntry(device.id, device)),
        );
      }
      _lastRefreshError = null;
      notifyListeners();
      return DeviceRefreshSuccess(devices);
    } on Object catch (error) {
      return _handleQueryError(error, projection, request);
    }
  }

  @override
  Future<DeviceRefreshResult> refreshDevices() {
    return _activeRefresh ??= _runRefresh().whenComplete(() {
      _activeRefresh = null;
    });
  }

  Future<DeviceRefreshResult> _runRefresh() async {
    if (_transportModeGateway.isSupported) await _readTransportState();
    if (!_canQuery) return _queryUnavailable();
    final projection = _projectionRevision;
    final request = ++_requestRevision;
    try {
      final discovered = await _queryWithSupersededRetry(
        _discoveryGateway.discoverDevices,
        projection,
        request,
      );
      if (!_isCurrentRequest(projection, request)) return _superseded();
      if (_transportModeGateway.isSupported &&
          discovered.any((device) => !_acceptsDevice(device))) {
        return _superseded();
      }
      final current = discovered.where(_acceptsDevice).toList(growable: false);
      if (transportMode == GarminConnectionMode.tethered) {
        _simulatorDevices = current;
      } else {
        await _persistPhysical(current, projection);
        if (!_isCurrentRequest(projection, request)) return _superseded();
        _physicalDescriptors = current;
        _physicalLiveDevices
          ..clear()
          ..addEntries(current.map((device) => MapEntry(device.id, device)));
      }
      _lastRefreshError = null;
      notifyListeners();
      return DeviceRefreshSuccess(devices);
    } on Object catch (error) {
      return _handleQueryError(error, projection, request, isRefresh: true);
    }
  }

  @override
  Future<void> setDefaultDevice(GarminDeviceId id) async {
    if (transportMode != GarminConnectionMode.wireless ||
        isTransportTransitioning ||
        !_isPhysicalDeviceId(id)) {
      return;
    }
    await _store.writeDefaultDeviceId(id);
    _physicalDefaultDeviceId = id;
    if (!_disposed) notifyListeners();
  }

  @override
  SendTargetResolution resolveSendTarget() => resolveDeviceSendTarget(
    devices: devices,
    defaultDeviceId: defaultDeviceId,
  );

  @override
  void dispose() {
    _disposed = true;
    _deviceUpdateSubscription?.cancel();
    _modeSubscription?.cancel();
    super.dispose();
  }

  Future<void> _readTransportState() async {
    final eventRevision = _modeEventRevision;
    try {
      final state = await _transportModeGateway.getState();
      if (!_disposed && eventRevision == _modeEventRevision) {
        _applyTransportState(state);
      }
    } on Object catch (error) {
      if (!_disposed && eventRevision == _modeEventRevision) {
        _applyTransportStateError(error);
      }
    }
  }

  void _applyTransportState(GarminTransportState state) {
    if (_disposed) return;
    final previous = _transportState;
    if (previous != null &&
        state.session.generation < previous.session.generation) {
      return;
    }
    final sessionChanged = previous?.session != state.session;
    final transitionChanged =
        previous?.isTransitioning != state.isTransitioning;
    final errorChanged =
        previous?.error?.code != state.error?.code ||
        previous?.error?.message != state.error?.message;
    final availabilityChanged = !_transportStateAvailable;
    if (!sessionChanged &&
        !transitionChanged &&
        !errorChanged &&
        !availabilityChanged) {
      return;
    }

    _transportState = state;
    _transportStateAvailable = true;
    if (sessionChanged || transitionChanged) {
      _projectionRevision++;
      _physicalLiveDevices.clear();
      _simulatorDevices = sessionChanged
          ? const []
          : _simulatorDevices.map(_unavailable).toList(growable: false);
    }
    if (state.error != null) {
      _invalidateActiveReadiness();
      _lastRefreshError = _discoveryError(state.error!);
    } else {
      _lastRefreshError = null;
    }
    notifyListeners();

    if (_loaded &&
        !state.isTransitioning &&
        (sessionChanged ||
            previous?.isTransitioning == true ||
            availabilityChanged) &&
        (state.error == null ||
            state.error!.code == GarminTransportErrorCode.storageFailure)) {
      unawaited(_hydrateAfterTransition(_projectionRevision));
    }
  }

  Future<void> _hydrateAfterTransition(int projection) async {
    // A native recovery may change generation while a discovery/hydration
    // request is completing. Let that request settle before querying again.
    await _activeHydration;
    await _activeRefresh;
    if (!_disposed && projection == _projectionRevision && _canQuery) {
      await hydrateTransport();
    }
  }

  void _applyTransportStateError(Object error) {
    if (_disposed) return;
    _transportStateAvailable = false;
    _projectionRevision++;
    _physicalLiveDevices.clear();
    _simulatorDevices = _simulatorDevices
        .map(_unavailable)
        .toList(growable: false);
    _lastRefreshError = _discoveryError(error);
    notifyListeners();
  }

  Future<void> _applyNativeDeviceUpdate(GarminDevice device) async {
    if (_disposed || !_loaded || !_acceptsDevice(device)) return;
    if (transportMode == GarminConnectionMode.tethered) {
      // The SDK exposes one simulator, including when it is disconnected.
      _simulatorDevices = [device];
      notifyListeners();
      return;
    }
    final index = _physicalDescriptors.indexWhere(
      (current) => current.id == device.id,
    );
    if (index == -1) return;
    final projection = _projectionRevision;
    final updated = List<GarminDevice>.of(_physicalDescriptors);
    updated[index] = device;
    _physicalDescriptors = updated;
    _physicalLiveDevices[device.id] = device;
    try {
      await _persistPhysical(updated, projection);
    } on Object catch (error) {
      if (!_disposed && projection == _projectionRevision) {
        _lastRefreshError = _discoveryError(error);
      }
    }
    if (!_disposed && projection == _projectionRevision) notifyListeners();
  }

  Future<void> _persistPhysical(
    List<GarminDevice> descriptors,
    int projection,
  ) {
    final write = _physicalWrites.then((_) async {
      if (!_disposed &&
          projection == _projectionRevision &&
          transportMode == GarminConnectionMode.wireless &&
          !isTransportTransitioning) {
        await _store.replaceAuthorizedDevices(descriptors);
      }
    });
    // Keep later authorized-device writes usable after a storage failure.
    _physicalWrites = write.then<void>((_) {}, onError: (Object _) {});
    return write;
  }

  bool get _canQuery =>
      !_disposed &&
      !isTransportTransitioning &&
      (!_transportModeGateway.isSupported || _transportStateAvailable);

  bool _acceptsDevice(GarminDevice device) {
    if (!_canQuery || device.transportMode != transportMode) return false;
    if (_transportModeGateway.isSupported &&
        !device.isFromSession(_transportState!.session)) {
      return false;
    }
    return transportMode == GarminConnectionMode.tethered
        ? device.id.value.startsWith('tethered:')
        : _isPhysicalDevice(device);
  }

  bool _isCurrentRequest(int projection, int request) =>
      _canQuery &&
      projection == _projectionRevision &&
      request == _requestRevision;

  Future<List<GarminDevice>> _queryWithSupersededRetry(
    Future<List<GarminDevice>> Function() query,
    int projection,
    int request,
  ) async {
    try {
      return await query();
    } on GarminDiscoveryError catch (error) {
      // Another engine may publish the latest snapshot while this query is
      // in progress. Retry once if the selected session is still current.
      if (error.code != GarminDiscoveryErrorCode.querySuperseded ||
          !_isCurrentRequest(projection, request)) {
        rethrow;
      }
      return query();
    }
  }

  DeviceRefreshResult _queryUnavailable() => DeviceRefreshFailure(
    _lastRefreshError ??
        const GarminDiscoveryError(
          GarminDiscoveryErrorCode.sdkUnavailable,
          'Garmin connection mode is changing or unavailable.',
        ),
  );

  DeviceRefreshResult _superseded() => const DeviceRefreshFailure(
    GarminDiscoveryError(
      GarminDiscoveryErrorCode.querySuperseded,
      'Garmin device readiness query was superseded.',
    ),
  );

  DeviceRefreshResult _handleQueryError(
    Object error,
    int projection,
    int request, {
    bool isRefresh = false,
  }) {
    if (!_isCurrentRequest(projection, request)) return _superseded();
    final failure = _discoveryError(error);
    if (isRefresh &&
        transportMode == GarminConnectionMode.wireless &&
        failure.code == GarminDiscoveryErrorCode.timeout &&
        devices.isNotEmpty) {
      _lastRefreshError = null;
      notifyListeners();
      return DeviceRefreshSuccess(devices);
    }
    _lastRefreshError = failure;
    notifyListeners();
    return DeviceRefreshFailure(failure);
  }

  void _invalidateActiveReadiness() {
    if (transportMode == GarminConnectionMode.tethered) {
      _simulatorDevices = _simulatorDevices
          .map(_unavailable)
          .toList(growable: false);
    } else {
      _physicalLiveDevices.clear();
    }
  }

  GarminDevice _unavailable(GarminDevice device) => device.copyWith(
    reachability: DeviceReachability.unknown,
    clearTransportSession: true,
  );

  GarminDiscoveryError _discoveryError(Object error) {
    if (error is GarminDiscoveryError) return error;
    if (error is GarminTransportError) {
      final code = switch (error.code) {
        GarminTransportErrorCode.garminConnectMissing =>
          GarminDiscoveryErrorCode.garminConnectMissing,
        GarminTransportErrorCode.unsupportedPlatform =>
          GarminDiscoveryErrorCode.unsupportedPlatform,
        GarminTransportErrorCode.sdkUnavailable ||
        GarminTransportErrorCode.transitionInProgress =>
          GarminDiscoveryErrorCode.sdkUnavailable,
        GarminTransportErrorCode.timeout => GarminDiscoveryErrorCode.timeout,
        GarminTransportErrorCode.invalidPayload ||
        GarminTransportErrorCode.invalidDeviceId =>
          GarminDiscoveryErrorCode.invalidPayload,
        _ => GarminDiscoveryErrorCode.nativeFailure,
      };
      return GarminDiscoveryError(code, error.message);
    }
    return GarminDiscoveryError(
      GarminDiscoveryErrorCode.nativeFailure,
      'Garmin device discovery failed: $error',
    );
  }

  bool _isPhysicalDevice(GarminDevice device) =>
      device.transportMode == GarminConnectionMode.wireless &&
      _isPhysicalDeviceId(device.id);

  bool _isPhysicalDeviceId(GarminDeviceId id) =>
      id.value.startsWith('physical:');
}
