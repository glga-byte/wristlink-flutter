import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../devices/domain/garmin_device.dart';
import '../devices/domain/garmin_device_id_codec.dart';
import '../devices/domain/garmin_transport.dart';
import '../payloads/message_contract.dart';
import 'garmin_transport_mode_gateway.dart';

abstract interface class GarminSendGateway {
  Future<GarminSendResult> sendMessage({
    required GarminDeviceId deviceId,
    required MessageEnvelope message,
    GarminTransportAdmission? admission,
  });
}

enum GarminSendStatus { deliveredToTransport }

class GarminSendResult {
  const GarminSendResult({
    required this.status,
    required this.requiresAcknowledgement,
  });

  final GarminSendStatus status;
  final bool requiresAcknowledgement;
}

enum GarminSendErrorCode {
  sdkUnavailable,
  deviceUnavailable,
  appNotInstalled,
  payloadTooLarge,
  transportTimeout,
  transportOutcomeUnknown,
  invalidDeviceId,
  unsupportedPlatform,
  nativeFailure,
}

class GarminSendError implements Exception {
  const GarminSendError(this.code, this.message);

  final GarminSendErrorCode code;
  final String message;

  @override
  String toString() => 'GarminSendError($code, $message)';
}

class MethodChannelGarminSendGateway implements GarminSendGateway {
  MethodChannelGarminSendGateway({
    MethodChannel channel = const MethodChannel('wristlink/garmin_send'),
    GarminDeviceIdCodec deviceIdCodec = const GarminDeviceIdCodec(),
    TargetPlatform? platform,
    String? flavor = appFlavor,
    bool isWeb = kIsWeb,
  }) : _channel = channel,
       _deviceIdCodec = deviceIdCodec,
       _platform = platform ?? defaultTargetPlatform,
       _flavor = flavor,
       _isWeb = isWeb;

  final MethodChannel _channel;
  final GarminDeviceIdCodec _deviceIdCodec;
  final TargetPlatform _platform;
  final String? _flavor;
  final bool _isWeb;
  static final _iosDeviceId = RegExp(
    r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
  );

  @override
  Future<GarminSendResult> sendMessage({
    required GarminDeviceId deviceId,
    required MessageEnvelope message,
    GarminTransportAdmission? admission,
  }) async {
    message.validate();
    final GarminTransportTarget target;
    try {
      target = _deviceIdCodec.toRaw(deviceId);
    } on GarminDeviceIdCodecException catch (error) {
      throw GarminSendError(GarminSendErrorCode.invalidDeviceId, error.message);
    }
    final isAndroid = _platform == TargetPlatform.android;
    final isIOS = _platform == TargetPlatform.iOS;
    final supportsTethered = supportsGarminTetheredMode(
      platform: _platform,
      flavor: _flavor,
      isWeb: _isWeb,
    );
    if (_isWeb ||
        (!isAndroid && !isIOS) ||
        (!supportsTethered && target.mode == GarminConnectionMode.tethered)) {
      throw const GarminSendError(
        GarminSendErrorCode.unsupportedPlatform,
        'The selected Garmin transport is unavailable on this platform or flavor.',
      );
    }
    final rawDeviceId = target.rawDeviceId;
    if ((isAndroid && !GarminDeviceIdCodec.isAndroidRawDeviceId(rawDeviceId)) ||
        (isIOS && _iosDeviceId.stringMatch(rawDeviceId) != rawDeviceId)) {
      throw const GarminSendError(
        GarminSendErrorCode.invalidDeviceId,
        'The Garmin device id does not match the platform native id format.',
      );
    }
    if (supportsTethered &&
        (admission == null ||
            admission.deviceId != deviceId ||
            admission.session.mode != target.mode ||
            admission.session.generation < 0 ||
            admission.messageId != message.id ||
            admission.token.trim().isEmpty)) {
      throw const GarminSendError(
        GarminSendErrorCode.sdkUnavailable,
        'The selected Garmin delivery admission is missing or obsolete.',
      );
    }
    if (!supportsTethered && admission != null) {
      throw const GarminSendError(
        GarminSendErrorCode.unsupportedPlatform,
        'Garmin delivery admission is unavailable on this platform or flavor.',
      );
    }

    try {
      await _channel.invokeMethod<Object?>('sendMessage', <String, Object?>{
        'deviceId': rawDeviceId,
        'message': message.toJson(),
        if (isAndroid) 'transportMode': target.mode.name,
        if (admission != null) ...{
          'sessionGeneration': admission.session.generation,
          'admissionToken': admission.token,
          'messageId': admission.messageId,
        },
      });
      return GarminSendResult(
        status: GarminSendStatus.deliveredToTransport,
        requiresAcknowledgement: message.kind.requiresAcknowledgement,
      );
    } on PlatformException catch (error) {
      throw mapGarminSendPlatformException(error);
    } on MissingPluginException {
      throw const GarminSendError(
        GarminSendErrorCode.sdkUnavailable,
        'Garmin message transport channel is unavailable.',
      );
    }
  }
}

class UnsupportedGarminSendGateway implements GarminSendGateway {
  const UnsupportedGarminSendGateway();

  @override
  Future<GarminSendResult> sendMessage({
    required GarminDeviceId deviceId,
    required MessageEnvelope message,
    GarminTransportAdmission? admission,
  }) async {
    throw const GarminSendError(
      GarminSendErrorCode.unsupportedPlatform,
      'Garmin message sending is not available on this platform.',
    );
  }
}

Object mapGarminSendPlatformException(PlatformException error) {
  if (_isTooLarge(error.code)) {
    return ContractError(
      ContractErrorCode.payloadTooLarge,
      error.message ?? 'Serialized Garmin app-message payload is too large.',
    );
  }

  final code = switch (error.code) {
    'sdkUnavailable' => GarminSendErrorCode.sdkUnavailable,
    'deviceUnavailable' => GarminSendErrorCode.deviceUnavailable,
    'appNotInstalled' => GarminSendErrorCode.appNotInstalled,
    'transportTimeout' => GarminSendErrorCode.transportTimeout,
    'transportOutcomeUnknown' => GarminSendErrorCode.transportOutcomeUnknown,
    'invalidDeviceId' => GarminSendErrorCode.invalidDeviceId,
    'unsupportedPlatform' => GarminSendErrorCode.unsupportedPlatform,
    _ => GarminSendErrorCode.nativeFailure,
  };

  return GarminSendError(code, error.message ?? 'Garmin send failed.');
}

bool _isTooLarge(String code) {
  return code == 'payloadTooLarge' ||
      code == 'BLE_REQUEST_TOO_LARGE' ||
      code == 'bleRequestTooLarge';
}
