import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../features/garmin_bridge/garmin_transport_mode_gateway.dart';

GarminTransportModeGateway createGarminTransportModeGateway({
  String? flavor = appFlavor,
  TargetPlatform? platform,
  bool isWeb = kIsWeb,
}) {
  if (supportsGarminTetheredMode(
    platform: platform ?? defaultTargetPlatform,
    flavor: flavor,
    isWeb: isWeb,
  )) {
    return MethodChannelGarminTransportModeGateway();
  }
  return const UnsupportedGarminTransportModeGateway();
}
