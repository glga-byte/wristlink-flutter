import 'package:flutter/material.dart';

import '../domain/device_directory.dart';
import '../domain/garmin_device.dart';
import '../domain/garmin_device_id_codec.dart';
import '../domain/garmin_transport.dart';

const garminConnectionSwitching = 'Switching Garmin connection…';
const simulatorConnectionGuidance =
    'Connect over ADB and run the WristLink Connect IQ app in the simulator.';

class DevicesPresentation {
  const DevicesPresentation({
    required this.featuredDevice,
    required this.rows,
    required this.emptyTitle,
    required this.emptyMessage,
    required this.errorMessage,
    required this.connectionGuidance,
  });

  final DeviceRowModel? featuredDevice;
  final List<DeviceRowModel> rows;
  final String emptyTitle;
  final String emptyMessage;
  final String? errorMessage;
  final String connectionGuidance;
}

class DeviceRowModel {
  const DeviceRowModel({
    required this.id,
    required this.name,
    required this.detail,
    required this.status,
    required this.statusColor,
    required this.accentColor,
    required this.isDefault,
    required this.icon,
  });

  final GarminDeviceId id;
  final String name;
  final String detail;
  final String status;
  final Color statusColor;
  final Color accentColor;
  final bool isDefault;
  final IconData icon;
}

DevicesPresentation mapDevicesPresentation({
  required List<GarminDevice> devices,
  GarminConnectionMode transportMode = GarminConnectionMode.wireless,
  GarminDiscoveryError? refreshError,
  DeviceDirectoryEmptyReason? emptyReason,
}) {
  final featured = devices
      .where((device) => device.isDefault && device.isReady)
      .map(mapDeviceRow)
      .firstOrNull;

  return DevicesPresentation(
    featuredDevice: featured,
    rows: devices
        .where((device) => device.id != featured?.id)
        .map(mapDeviceRow)
        .toList(growable: false),
    emptyTitle: _emptyTitle(emptyReason),
    emptyMessage: _emptyMessage(emptyReason),
    errorMessage: refreshError == null
        ? null
        : _discoveryErrorMessage(refreshError),
    connectionGuidance: transportMode == GarminConnectionMode.tethered
        ? simulatorConnectionGuidance
        : 'Check companion install per device and use the default reachable watch first.',
  );
}

DeviceRowModel mapDeviceRow(GarminDevice device) {
  return DeviceRowModel(
    id: device.id,
    name: device.name,
    detail: _detail(device),
    status: _status(device),
    statusColor: _statusColor(device),
    accentColor: _accentColor(device),
    isDefault: device.isDefault,
    icon: device.transportMode == GarminConnectionMode.tethered
        ? Icons.monitor_outlined
        : Icons.watch,
  );
}

String _detail(GarminDevice device) {
  if (device.transportMode == GarminConnectionMode.tethered) {
    return [
      if (device.isDefault) 'Default target',
      switch (device.reachability) {
        DeviceReachability.reachable => 'ADB connected',
        DeviceReachability.offline => 'ADB disconnected',
        _ => 'ADB connection unavailable',
      },
      if (device.reachability == DeviceReachability.reachable)
        device.isReady ? 'App endpoint ready' : 'App endpoint unavailable',
    ].join(' · ');
  }
  final reachability = switch (device.reachability) {
    DeviceReachability.reachable => 'Reachable now',
    DeviceReachability.nearby => 'Nearby',
    DeviceReachability.offline => 'Offline',
    DeviceReachability.sending => 'Sending test',
    DeviceReachability.failed => 'Failed test state',
    DeviceReachability.unknown => 'Connection unknown',
  };
  final companion = switch (device.companionInstallState) {
    CompanionInstallState.installed => 'companion installed',
    CompanionInstallState.missing => 'companion missing',
    CompanionInstallState.unknown => 'companion unknown',
  };
  final defaultLabel = device.isDefault ? 'Default watch' : null;
  return [
    defaultLabel,
    reachability,
    companion,
  ].whereType<String>().join(' · ');
}

String _status(GarminDevice device) {
  return switch (device.readiness) {
    DeviceReadiness.ready => 'connected',
    DeviceReadiness.needsSetup => 'setup',
    DeviceReadiness.testing => switch (device.reachability) {
      DeviceReachability.sending => 'sending',
      DeviceReachability.failed => 'failed',
      _ => 'testing',
    },
    DeviceReadiness.unavailable =>
      device.transportMode == GarminConnectionMode.tethered &&
              device.reachability == DeviceReachability.reachable
          ? 'not ready'
          : 'offline',
  };
}

Color _statusColor(GarminDevice device) {
  return switch (device.readiness) {
    DeviceReadiness.ready => const Color(0xFF2F7D80),
    DeviceReadiness.needsSetup => const Color(0xFFD8444A),
    DeviceReadiness.testing => const Color(0xFF111111),
    DeviceReadiness.unavailable => const Color(0xFF6F6F69),
  };
}

Color _accentColor(GarminDevice device) {
  if (device.isDefault && device.isReady) {
    return const Color(0xFF111111);
  }
  return switch (device.readiness) {
    DeviceReadiness.ready => const Color(0xFF2F7D80),
    DeviceReadiness.needsSetup => const Color(0xFFD8444A),
    DeviceReadiness.testing => const Color(0xFF111111),
    DeviceReadiness.unavailable => const Color(0xFF6F6F69),
  };
}

String _discoveryErrorMessage(GarminDiscoveryError error) {
  return switch (error.code) {
    GarminDiscoveryErrorCode.garminConnectMissing =>
      'Garmin Connect is not installed.',
    GarminDiscoveryErrorCode.authorizationCancelled =>
      'Garmin device authorization was cancelled.',
    GarminDiscoveryErrorCode.noAuthorizedDevices =>
      'No authorized Garmin devices were returned.',
    GarminDiscoveryErrorCode.timeout => 'Garmin device discovery timed out.',
    GarminDiscoveryErrorCode.unsupportedPlatform =>
      'Garmin discovery is not available on this platform.',
    GarminDiscoveryErrorCode.sdkUnavailable =>
      'Garmin Connect IQ SDK is unavailable.',
    GarminDiscoveryErrorCode.invalidPayload =>
      'Garmin discovery returned an invalid device payload.',
    GarminDiscoveryErrorCode.querySuperseded => error.message,
    GarminDiscoveryErrorCode.nativeFailure => error.message,
  };
}

String _emptyTitle(DeviceDirectoryEmptyReason? reason) {
  return switch (reason) {
    DeviceDirectoryEmptyReason.unsupportedPlatform =>
      'Garmin discovery unavailable',
    DeviceDirectoryEmptyReason.simulatorUnavailable =>
      'No Connect IQ simulator',
    DeviceDirectoryEmptyReason.noAuthorizedDevices ||
    null => 'No Garmin devices',
  };
}

String _emptyMessage(DeviceDirectoryEmptyReason? reason) {
  return switch (reason) {
    DeviceDirectoryEmptyReason.unsupportedPlatform =>
      'Use a supported Android or iOS device to authorize Garmin Connect IQ devices.',
    DeviceDirectoryEmptyReason.simulatorUnavailable =>
      'Start the simulator, then refresh devices.',
    DeviceDirectoryEmptyReason.noAuthorizedDevices ||
    null => 'Refresh to authorize Garmin Connect IQ devices.',
  };
}

class ShareConfirmReadiness {
  const ShareConfirmReadiness({
    required this.foundWatchLabel,
    required this.companionInstalledLabel,
    required this.canSend,
  });

  final String foundWatchLabel;
  final String companionInstalledLabel;
  final bool canSend;
}

ShareConfirmReadiness mapShareConfirmReadiness(
  SendTargetResolution resolution, {
  GarminConnectionMode transportMode = GarminConnectionMode.wireless,
}) {
  final target = switch (resolution) {
    SendTargetReady(:final device) => device,
    SendTargetUnavailable(:final device) => device,
  };
  if ((target?.transportMode ?? transportMode) ==
      GarminConnectionMode.tethered) {
    final isReady = resolution is SendTargetReady;
    return ShareConfirmReadiness(
      foundWatchLabel: target == null
          ? 'No Connect IQ simulator found'
          : isReady
          ? '${target.name} found'
          : '${target.name} not ready',
      companionInstalledLabel: isReady
          ? 'Simulator app endpoint ready'
          : 'Simulator app endpoint unavailable',
      canSend: isReady,
    );
  }
  return switch (resolution) {
    SendTargetReady(:final device) => ShareConfirmReadiness(
      foundWatchLabel: '${device.name} found',
      companionInstalledLabel: 'Companion app installed',
      canSend: true,
    ),
    SendTargetUnavailable(:final device, :final reason) =>
      ShareConfirmReadiness(
        foundWatchLabel: device == null
            ? 'No default watch found'
            : '${device.name} not ready',
        companionInstalledLabel:
            reason == SendTargetUnavailableReason.companionMissing
            ? 'Companion app missing'
            : 'Companion app not confirmed',
        canSend: false,
      ),
  };
}

class PointConfirmationReadiness {
  const PointConfirmationReadiness({
    required this.device,
    required this.canSubmit,
    required this.willQueue,
    required this.appReady,
    required this.watchLabel,
    required this.watchState,
    required this.appLabel,
    required this.appState,
    required this.setupActionLabel,
    required this.deliveryMessage,
    this.sendActionLabel = 'Send to watch',
    this.connectionGuidance,
  });

  final GarminDevice? device;
  final bool canSubmit;
  final bool willQueue;
  final bool appReady;
  final String watchLabel;
  final String watchState;
  final String appLabel;
  final String appState;
  final String setupActionLabel;
  final String deliveryMessage;
  final String sendActionLabel;
  final String? connectionGuidance;
}

PointConfirmationReadiness mapPointConfirmationReadiness(
  SendTargetResolution resolution, {
  required GarminConnectionMode transportMode,
  bool isTransitioning = false,
}) {
  final target = switch (resolution) {
    SendTargetReady(:final device) => device,
    SendTargetUnavailable(:final device) => device,
  };
  final isSimulator =
      (target?.transportMode ?? transportMode) == GarminConnectionMode.tethered;
  if (isTransitioning) {
    return PointConfirmationReadiness(
      device: target,
      canSubmit: false,
      willQueue: false,
      appReady: false,
      watchLabel: target?.name ?? 'Garmin send target',
      watchState: 'unavailable',
      appLabel: 'App connection unavailable',
      appState: 'unavailable',
      setupActionLabel: 'Open Devices',
      sendActionLabel: isSimulator ? 'Send to simulator' : 'Send to watch',
      deliveryMessage: garminConnectionSwitching,
    );
  }
  if (isSimulator) {
    final isReady = resolution is SendTargetReady;
    final canQueue = target != null && !isReady;
    return PointConfirmationReadiness(
      device: target,
      canSubmit: isReady || canQueue,
      willQueue: canQueue,
      appReady: isReady,
      watchLabel: target == null
          ? 'No Connect IQ simulator found'
          : isReady
          ? '${target.name} found'
          : target.name,
      watchState: isReady
          ? 'ready'
          : target == null
          ? 'setup needed'
          : target.reachability == DeviceReachability.reachable
          ? 'not ready'
          : 'offline',
      appLabel: isReady
          ? 'Simulator app endpoint ready'
          : 'Simulator app endpoint unavailable',
      appState: isReady ? 'ok' : 'unavailable',
      setupActionLabel: 'Open Devices',
      sendActionLabel: 'Send to simulator',
      deliveryMessage: isReady
          ? 'WristLink will attempt delivery immediately.'
          : canQueue
          ? 'The point will stay queued until the simulator is ready.'
          : 'Connect the simulator before creating a queue record.',
      connectionGuidance: isReady ? null : simulatorConnectionGuidance,
    );
  }

  if (resolution case SendTargetReady(:final device)) {
    return PointConfirmationReadiness(
      device: device,
      canSubmit: true,
      willQueue: false,
      appReady: true,
      watchLabel: '${device.name} found',
      watchState: 'ready',
      appLabel: 'Companion app installed',
      appState: 'ok',
      setupActionLabel: 'Open Devices',
      deliveryMessage: 'WristLink will attempt delivery immediately.',
    );
  }
  final unavailable = resolution as SendTargetUnavailable;
  final device = unavailable.device;
  final appReady =
      device?.companionInstallState == CompanionInstallState.installed;
  final knownOffline =
      device != null &&
      appReady &&
      (unavailable.reason == SendTargetUnavailableReason.defaultDeviceOffline ||
          unavailable.reason == SendTargetUnavailableReason.deviceNotReady);
  return PointConfirmationReadiness(
    device: device,
    canSubmit: knownOffline,
    willQueue: knownOffline,
    appReady: appReady,
    watchLabel: device == null ? 'No default watch found' : device.name,
    watchState: knownOffline ? 'offline' : 'setup needed',
    appLabel: appReady
        ? 'Companion app installed'
        : 'Companion app missing or not confirmed',
    appState: appReady ? 'ok' : 'setup',
    setupActionLabel: device == null ? 'Choose default watch' : 'Set up watch',
    deliveryMessage: knownOffline
        ? 'The point will stay queued and retry when the watch reconnects.'
        : 'Complete watch setup before creating a queue record.',
  );
}

bool isTetheredDeliveryTarget(GarminDeviceId? deviceId) =>
    const GarminDeviceIdCodec().tryMode(deviceId) ==
    GarminConnectionMode.tethered;

String mapDeliveryTargetName(
  GarminDeviceId? deviceId,
  List<GarminDevice> devices,
) {
  final target = devices.where((device) => device.id == deviceId).firstOrNull;
  return target?.name ??
      (isTetheredDeliveryTarget(deviceId)
          ? 'Connect IQ Simulator'
          : 'Selected watch');
}
