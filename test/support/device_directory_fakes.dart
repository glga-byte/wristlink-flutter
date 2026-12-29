import 'dart:async';

import 'package:wristlink_flutter/features/devices/domain/garmin_device.dart';
import 'package:wristlink_flutter/features/devices/domain/garmin_transport.dart';
import 'package:wristlink_flutter/features/garmin_bridge/garmin_device_discovery_gateway.dart';
import 'package:wristlink_flutter/features/garmin_bridge/garmin_transport_mode_gateway.dart';

class FixedDeviceDiscoveryGateway implements GarminDeviceDiscoveryGateway {
  const FixedDeviceDiscoveryGateway(this.devices);

  final List<GarminDevice> devices;

  @override
  Stream<GarminDevice> get deviceUpdates => const Stream.empty();

  @override
  Future<List<GarminDevice>> discoverDevices() async => devices;

  @override
  Future<List<GarminDevice>> hydrateTransport(
    List<GarminDevice> authorizedDevices,
  ) async => devices;
}

class FakeTransportModeGateway implements GarminTransportModeGateway {
  FakeTransportModeGateway(this.state, {this.events});

  GarminTransportState state;
  final List<String>? events;
  final _updates = StreamController<GarminTransportState>.broadcast(sync: true);

  @override
  bool get isSupported => true;

  @override
  Future<GarminTransportState> getState() async {
    events?.add('mode:${state.session.mode.name}');
    return state;
  }

  @override
  Stream<GarminTransportState> get stateUpdates => _updates.stream;

  void emit(GarminTransportState next) {
    state = next;
    _updates.add(next);
  }

  @override
  Future<GarminTransportState> setMode(GarminConnectionMode mode) async {
    emit(GarminTransportState(session: state.session, isTransitioning: true));
    emit(
      GarminTransportState(
        session: (mode: mode, generation: state.session.generation + 1),
        isTransitioning: false,
      ),
    );
    return state;
  }

  @override
  Future<GarminTransportAdmission?> acquireAdmission({
    required GarminDeviceId deviceId,
    required GarminTransportSession session,
    required String messageId,
    required DateTime deadline,
  }) async {
    events?.add('admit:$messageId');
    if (state.isTransitioning || state.session != session) return null;
    return (
      session: session,
      deviceId: deviceId,
      messageId: messageId,
      token: messageId,
    );
  }

  @override
  Future<bool> updateAdmissionDeadline(
    GarminTransportAdmission admission,
    DateTime deadline,
  ) async {
    events?.add('deadline:${admission.token}');
    return true;
  }

  @override
  Future<bool> releaseAdmission(GarminTransportAdmission admission) async {
    events?.add('release:${admission.token}');
    return true;
  }

  Future<void> close() => _updates.close();
}
