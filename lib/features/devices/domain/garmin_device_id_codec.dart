import 'garmin_device.dart';
import 'garmin_transport.dart';
import 'physical_device_id_codec.dart';

/// Converts native transport identities to and from durable canonical ids.
final class GarminDeviceIdCodec {
  const GarminDeviceIdCodec();

  static const _physical = PhysicalDeviceIdCodec();
  static const _physicalPrefix = 'physical:';
  static const _tetheredPrefix = 'tethered:';
  static final _numericId = RegExp(r'^-?[0-9]+$');

  GarminDeviceId fromRaw(
    String rawDeviceId, {
    required GarminConnectionMode mode,
  }) {
    if (mode == GarminConnectionMode.wireless) {
      try {
        return _physical.fromRaw(rawDeviceId);
      } on PhysicalDeviceIdCodecException catch (error) {
        throw GarminDeviceIdCodecException(error.message);
      }
    }
    _validateTethered(rawDeviceId);
    return GarminDeviceId('$_tetheredPrefix$rawDeviceId');
  }

  GarminTransportTarget toRaw(GarminDeviceId deviceId) {
    final canonicalId = deviceId.value;
    if (canonicalId.startsWith(_physicalPrefix)) {
      try {
        return (
          mode: GarminConnectionMode.wireless,
          rawDeviceId: _physical.toRaw(deviceId),
        );
      } on PhysicalDeviceIdCodecException catch (error) {
        throw GarminDeviceIdCodecException(error.message);
      }
    }
    if (canonicalId.startsWith(_tetheredPrefix)) {
      final rawDeviceId = canonicalId.substring(_tetheredPrefix.length);
      _validateTethered(rawDeviceId);
      return (mode: GarminConnectionMode.tethered, rawDeviceId: rawDeviceId);
    }
    throw const GarminDeviceIdCodecException(
      'Garmin device id must use the physical or tethered namespace.',
    );
  }

  GarminConnectionMode? tryMode(GarminDeviceId? deviceId) {
    if (deviceId == null) return null;
    try {
      return toRaw(deviceId).mode;
    } on GarminDeviceIdCodecException {
      return null;
    }
  }

  void _validateTethered(String rawDeviceId) {
    if (!isAndroidRawDeviceId(rawDeviceId)) {
      throw const GarminDeviceIdCodecException(
        'Garmin tethered device id contains an invalid raw native id.',
      );
    }
  }

  static bool isAndroidRawDeviceId(String rawDeviceId) {
    // IQDevice.deviceIdentifier is a signed Java long. Preserve the SDK's
    // decimal representation and reject ambiguous or non-numeric aliases.
    final numericId = int.tryParse(rawDeviceId);
    return _numericId.stringMatch(rawDeviceId) == rawDeviceId &&
        numericId != null &&
        numericId.toString() == rawDeviceId;
  }
}

final class GarminDeviceIdCodecException implements Exception {
  const GarminDeviceIdCodecException(this.message);

  final String message;

  @override
  String toString() => 'GarminDeviceIdCodecException($message)';
}
