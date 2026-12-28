import 'package:flutter_test/flutter_test.dart';
import 'package:wristlink_flutter/features/devices/domain/garmin_device.dart';
import 'package:wristlink_flutter/features/devices/domain/garmin_device_id_codec.dart';
import 'package:wristlink_flutter/features/devices/domain/garmin_transport.dart';
import 'package:wristlink_flutter/features/devices/domain/physical_device_id_codec.dart';

void main() {
  const codec = GarminDeviceIdCodec();

  test('preserves Android and iOS physical ids', () {
    for (final rawId in ['12345', 'ad5d9a2e-2f51-4f20-a1c6-70cb988ac560']) {
      final canonicalId = codec.fromRaw(
        rawId,
        mode: GarminConnectionMode.wireless,
      );

      expect(canonicalId, GarminDeviceId('physical:$rawId'));
      expect(codec.toRaw(canonicalId), (
        mode: GarminConnectionMode.wireless,
        rawDeviceId: rawId,
      ));
      expect(const PhysicalDeviceIdCodec().toRaw(canonicalId), rawId);
    }
  });

  test('round-trips the SDK simulator id without a raw-id collision', () {
    const rawId = '12345';
    final simulator = codec.fromRaw(rawId, mode: GarminConnectionMode.tethered);
    final physical = codec.fromRaw(rawId, mode: GarminConnectionMode.wireless);

    expect(simulator, const GarminDeviceId('tethered:12345'));
    expect(simulator, isNot(physical));
    expect(codec.toRaw(simulator), (
      mode: GarminConnectionMode.tethered,
      rawDeviceId: rawId,
    ));
    expect(codec.toRaw(physical).rawDeviceId, rawId);
    expect(
      () => const PhysicalDeviceIdCodec().toRaw(simulator),
      throwsA(isA<PhysicalDeviceIdCodecException>()),
    );
  });

  test('rejects malformed, ambiguous and synthetic canonical ids', () {
    for (final id in [
      '',
      '12345',
      'emulator:12345',
      'physical:',
      'physical:physical:12345',
      'physical:tethered:12345',
      'physical: 12345',
      'tethered:',
      'tethered:physical:12345',
      'tethered:tethered:12345',
      'tethered:ad5d9a2e-2f51-4f20-a1c6-70cb988ac560',
      'tethered:12345\n',
      'tethered:012345',
      'tethered:+12345',
      'tethered:0x123',
      'tethered:9223372036854775808',
    ]) {
      expect(
        () => codec.toRaw(GarminDeviceId(id)),
        throwsA(isA<GarminDeviceIdCodecException>()),
        reason: id,
      );
    }
  });

  test('rejects non-numeric or pre-namespaced tethered discovery ids', () {
    for (final rawId in ['', 'Simulator', 'physical:12345', 'tethered:12345']) {
      expect(
        () => codec.fromRaw(rawId, mode: GarminConnectionMode.tethered),
        throwsA(isA<GarminDeviceIdCodecException>()),
        reason: rawId,
      );
    }
  });

  test('session equality includes mode and generation', () {
    const GarminTransportSession session = (
      mode: GarminConnectionMode.tethered,
      generation: 1,
    );
    expect(session, (mode: GarminConnectionMode.tethered, generation: 1));
    expect(
      session,
      isNot((mode: GarminConnectionMode.wireless, generation: 1)),
    );
    expect(
      session,
      isNot((mode: GarminConnectionMode.tethered, generation: 2)),
    );
  });
}
