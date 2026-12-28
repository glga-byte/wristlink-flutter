import 'dart:io';

import 'package:flutter/foundation.dart';

import '../../features/garmin_bridge/garmin_acknowledgement_gateway.dart';
import '../../features/garmin_bridge/garmin_send_gateway.dart';

GarminSendGateway createGarminSendGateway() {
  if (Platform.isAndroid) {
    return MethodChannelGarminSendGateway(platform: TargetPlatform.android);
  }
  if (Platform.isIOS) {
    return MethodChannelGarminSendGateway(platform: TargetPlatform.iOS);
  }
  return const UnsupportedGarminSendGateway();
}

GarminAcknowledgementGateway createGarminAcknowledgementGateway() {
  if (Platform.isAndroid || Platform.isIOS) {
    return EventChannelGarminAcknowledgementGateway();
  }
  return const UnsupportedGarminAcknowledgementGateway();
}
