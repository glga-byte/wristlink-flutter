import 'package:flutter/services.dart';

import '../devices/domain/garmin_device.dart';
import '../devices/domain/garmin_device_id_codec.dart';
import '../devices/domain/garmin_transport.dart';

typedef GarminTransportAdmission = ({
  GarminTransportSession session,
  GarminDeviceId deviceId,
  String messageId,
  String token,
});

bool supportsGarminTetheredMode({
  required TargetPlatform platform,
  required String? flavor,
  required bool isWeb,
}) => !isWeb && platform == TargetPlatform.android && flavor == 'dev';

class GarminTransportState {
  const GarminTransportState({
    required this.session,
    required this.isTransitioning,
    this.error,
  });

  final GarminTransportSession session;
  final bool isTransitioning;
  final GarminTransportError? error;
}

enum GarminTransportErrorCode {
  unsupportedPlatform,
  invalidPayload,
  invalidDeviceId,
  storageFailure,
  sdkUnavailable,
  garminConnectMissing,
  transitionInProgress,
  timeout,
  nativeFailure,
}

class GarminTransportError implements Exception {
  const GarminTransportError(this.code, this.message);

  final GarminTransportErrorCode code;
  final String message;

  @override
  String toString() => 'GarminTransportError($code, $message)';
}

abstract interface class GarminTransportModeGateway {
  bool get isSupported;

  Future<GarminTransportState> getState();

  Stream<GarminTransportState> get stateUpdates;

  Future<GarminTransportState> setMode(GarminConnectionMode mode);

  /// Acquires admission before claiming a durable queue row. Null means the
  /// requested target/session cannot currently be admitted.
  Future<GarminTransportAdmission?> acquireAdmission({
    required GarminDeviceId deviceId,
    required GarminTransportSession session,
    required String messageId,
    required DateTime deadline,
  });

  /// Updates the native lease to the same recovery deadline the queue uses.
  /// False indicates that the token has already expired or been released.
  Future<bool> updateAdmissionDeadline(
    GarminTransportAdmission admission,
    DateTime deadline,
  );

  /// Releases the session-scoped token after the durable attempt has settled.
  /// A late release returns false without affecting other admissions.
  Future<bool> releaseAdmission(GarminTransportAdmission admission);
}

class MethodChannelGarminTransportModeGateway
    implements GarminTransportModeGateway {
  MethodChannelGarminTransportModeGateway({
    MethodChannel channel = const MethodChannel(
      'wristlink/garmin_transport_mode',
    ),
    EventChannel eventChannel = const EventChannel(
      'wristlink/garmin_transport_mode_events',
    ),
  }) : _channel = channel,
       _eventChannel = eventChannel;

  final MethodChannel _channel;
  final EventChannel _eventChannel;
  static const _idCodec = GarminDeviceIdCodec();

  @override
  bool get isSupported => true;

  @override
  late final Stream<GarminTransportState> stateUpdates = _eventChannel
      .receiveBroadcastStream()
      .map(_parseTransportState)
      .handleError((Object error) => throw _mapChannelError(error));

  @override
  Future<GarminTransportState> getState() async {
    return _parseTransportState(await _invoke('getState'));
  }

  @override
  Future<GarminTransportState> setMode(GarminConnectionMode mode) async {
    return _parseTransportState(
      await _invoke('setMode', {'transportMode': mode.name}),
    );
  }

  @override
  Future<GarminTransportAdmission?> acquireAdmission({
    required GarminDeviceId deviceId,
    required GarminTransportSession session,
    required String messageId,
    required DateTime deadline,
  }) async {
    final GarminTransportTarget target;
    try {
      target = _idCodec.toRaw(deviceId);
    } on GarminDeviceIdCodecException catch (error) {
      throw GarminTransportError(
        GarminTransportErrorCode.invalidDeviceId,
        error.message,
      );
    }
    if (target.mode != session.mode) return null;
    if (!GarminDeviceIdCodec.isAndroidRawDeviceId(target.rawDeviceId)) {
      throw const GarminTransportError(
        GarminTransportErrorCode.invalidDeviceId,
        'Android Garmin device ids must contain a numeric native id.',
      );
    }

    final token = await _invoke('acquireAdmission', {
      ..._sessionArguments(session),
      'deviceId': target.rawDeviceId,
      'messageId': messageId,
      'deadlineEpochMillis': deadline.millisecondsSinceEpoch,
    });
    if (token == null) return null;
    if (token is! String || token.trim().isEmpty) {
      throw const GarminTransportError(
        GarminTransportErrorCode.invalidPayload,
        'Invalid Garmin transport admission token.',
      );
    }
    return (
      session: session,
      deviceId: deviceId,
      messageId: messageId,
      token: token,
    );
  }

  @override
  Future<bool> updateAdmissionDeadline(
    GarminTransportAdmission admission,
    DateTime deadline,
  ) async {
    return _parseAdmissionResult(
      await _invoke('updateAdmissionDeadline', {
        ..._admissionArguments(admission),
        'deadlineEpochMillis': deadline.millisecondsSinceEpoch,
      }),
    );
  }

  @override
  Future<bool> releaseAdmission(GarminTransportAdmission admission) async {
    return _parseAdmissionResult(
      await _invoke('releaseAdmission', _admissionArguments(admission)),
    );
  }

  Future<Object?> _invoke(
    String method, [
    Map<String, Object?>? arguments,
  ]) async {
    try {
      return await _channel.invokeMethod<Object?>(method, arguments);
    } on PlatformException catch (error) {
      throw _mapChannelError(error);
    } on MissingPluginException catch (error) {
      throw _mapChannelError(error);
    }
  }
}

class UnsupportedGarminTransportModeGateway
    implements GarminTransportModeGateway {
  const UnsupportedGarminTransportModeGateway();

  static const _unsupported = GarminTransportError(
    GarminTransportErrorCode.unsupportedPlatform,
    'Connect IQ Simulator mode is unavailable on this platform or flavor.',
  );

  @override
  bool get isSupported => false;

  @override
  Stream<GarminTransportState> get stateUpdates => const Stream.empty();

  @override
  Future<GarminTransportState> getState() async => throw _unsupported;

  @override
  Future<GarminTransportState> setMode(GarminConnectionMode mode) async =>
      throw _unsupported;

  @override
  Future<GarminTransportAdmission?> acquireAdmission({
    required GarminDeviceId deviceId,
    required GarminTransportSession session,
    required String messageId,
    required DateTime deadline,
  }) async => throw _unsupported;

  @override
  Future<bool> updateAdmissionDeadline(
    GarminTransportAdmission admission,
    DateTime deadline,
  ) async => throw _unsupported;

  @override
  Future<bool> releaseAdmission(GarminTransportAdmission admission) async =>
      throw _unsupported;
}

Map<String, Object?> _sessionArguments(GarminTransportSession session) => {
  'transportMode': session.mode.name,
  'sessionGeneration': session.generation,
};

Map<String, Object?> _admissionArguments(GarminTransportAdmission admission) =>
    {..._sessionArguments(admission.session), 'token': admission.token};

GarminTransportState _parseTransportState(Object? payload) {
  if (payload is Map) {
    final mode = switch (payload['transportMode']) {
      'wireless' => GarminConnectionMode.wireless,
      'tethered' => GarminConnectionMode.tethered,
      _ => null,
    };
    final generation = payload['sessionGeneration'];
    final isTransitioning = payload['isTransitioning'];
    final error = payload['error'];
    if (mode != null &&
        generation is int &&
        generation >= 0 &&
        isTransitioning is bool &&
        (error == null ||
            (error is Map &&
                error['code'] is String &&
                error['message'] is String))) {
      return GarminTransportState(
        session: (mode: mode, generation: generation),
        isTransitioning: isTransitioning,
        error: error == null
            ? null
            : _transportError(
                error['code'] as String,
                error['message'] as String,
              ),
      );
    }
  }
  throw const GarminTransportError(
    GarminTransportErrorCode.invalidPayload,
    'Invalid Garmin transport state payload.',
  );
}

bool _parseAdmissionResult(Object? response) {
  if (response is bool) return response;
  throw const GarminTransportError(
    GarminTransportErrorCode.invalidPayload,
    'Invalid Garmin transport admission result.',
  );
}

Object _mapChannelError(Object error) {
  if (error is PlatformException) {
    return _transportError(
      error.code,
      error.message ?? 'Garmin transport failed.',
    );
  }
  if (error is MissingPluginException) {
    return const GarminTransportError(
      GarminTransportErrorCode.sdkUnavailable,
      'Garmin transport mode channel is unavailable.',
    );
  }
  return error;
}

GarminTransportError _transportError(String code, String message) {
  return GarminTransportError(
    GarminTransportErrorCode.values.firstWhere(
      (errorCode) => errorCode.name == code,
      orElse: () => GarminTransportErrorCode.nativeFailure,
    ),
    message,
  );
}
