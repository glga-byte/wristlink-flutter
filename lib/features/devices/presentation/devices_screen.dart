import 'package:flutter/material.dart';

import '../domain/device_directory.dart';
import '../domain/garmin_transport.dart';
import 'device_presentation_models.dart';

class DevicesScreen extends StatefulWidget {
  const DevicesScreen({required this.directory, super.key});

  final DeviceDirectoryController directory;

  @override
  State<DevicesScreen> createState() => _DevicesScreenState();
}

class _DevicesScreenState extends State<DevicesScreen> {
  bool _refreshing = false;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.directory,
      builder: (context, _) {
        final directory = widget.directory;
        final devices = directory.devices;
        final isTransitioning = directory.isTransportTransitioning;
        final presentation = mapDevicesPresentation(
          devices: devices,
          transportMode: directory.transportMode,
          refreshError: directory.lastRefreshError,
          emptyReason: directory.emptyReason,
        );

        return SafeArea(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(24, 28, 24, 24),
            children: [
              const _SectionLabel('GARMIN CONNECT IQ'),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Devices',
                      style: Theme.of(context).textTheme.displaySmall?.copyWith(
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  IconButton.filledTonal(
                    tooltip: 'Refresh Garmin devices',
                    onPressed: _refreshing || isTransitioning
                        ? null
                        : _refreshDevices,
                    icon: _refreshing
                        ? const SizedBox.square(
                            dimension: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.refresh_rounded),
                  ),
                ],
              ),
              const SizedBox(height: 22),
              if (isTransitioning) const _SwitchingConnection(),
              if (presentation.errorMessage != null) ...[
                _InlineMessage(
                  icon: Icons.error_outline,
                  message: presentation.errorMessage!,
                ),
                const SizedBox(height: 16),
              ],
              if (devices.isEmpty && !isTransitioning)
                _EmptyDevices(presentation: presentation)
              else if (devices.isNotEmpty) ...[
                if (presentation.featuredDevice != null) ...[
                  _FeaturedDevice(device: presentation.featuredDevice!),
                  const SizedBox(height: 20),
                ],
                const Divider(height: 1),
                for (final row in presentation.rows) _DeviceListItem(row: row),
              ],
              if (!isTransitioning) ...[
                const SizedBox(height: 30),
                const _SectionLabel('BEFORE SENDING'),
                const SizedBox(height: 14),
                _GuidanceRow(text: presentation.connectionGuidance),
              ],
            ],
          ),
        );
      },
    );
  }

  Future<void> _refreshDevices() async {
    setState(() {
      _refreshing = true;
    });
    try {
      await widget.directory.refreshDevices();
    } finally {
      if (mounted) {
        setState(() {
          _refreshing = false;
        });
      }
    }
  }
}

class DefaultWatchScreen extends StatelessWidget {
  const DefaultWatchScreen({required this.directory, super.key});

  final DeviceDirectoryController directory;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Default watch')),
      body: AnimatedBuilder(
        animation: directory,
        builder: (context, _) {
          final devices = directory.devices;
          final isSimulator =
              directory.transportMode == GarminConnectionMode.tethered;
          if (directory.isTransportTransitioning) {
            return const Padding(
              padding: EdgeInsets.all(24),
              child: _SwitchingConnection(),
            );
          }
          if (devices.isEmpty && !isSimulator) {
            return const Center(child: Text('No Garmin devices available'));
          }

          return ListView(
            padding: const EdgeInsets.fromLTRB(24, 12, 24, 24),
            children: [
              const _SectionLabel('SEND TARGET'),
              const SizedBox(height: 8),
              Text(
                isSimulator
                    ? devices.isEmpty
                          ? 'No Connect IQ simulator'
                          : 'WristLink automatically selects the Connect IQ simulator.'
                    : 'Choose the watch WristLink sends to first.',
                style: Theme.of(context).textTheme.bodyLarge,
              ),
              const SizedBox(height: 16),
              for (final device in devices)
                _DefaultWatchRow(
                  row: mapDeviceRow(device),
                  onTap: isSimulator
                      ? null
                      : () => directory.setDefaultDevice(device.id),
                ),
              if (isSimulator && devices.every((device) => !device.isReady))
                const Padding(
                  padding: EdgeInsets.only(top: 16),
                  child: Text(simulatorConnectionGuidance),
                ),
            ],
          );
        },
      ),
    );
  }
}

class _DefaultWatchRow extends StatelessWidget {
  const _DefaultWatchRow({required this.row, required this.onTap});

  final DeviceRowModel row;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: _DeviceIcon(color: row.accentColor, icon: row.icon),
          title: Text(
            row.name,
            style: const TextStyle(fontWeight: FontWeight.w800),
          ),
          subtitle: Text(row.detail),
          trailing: row.isDefault
              ? const Icon(Icons.check_circle, color: Color(0xFF2F7D80))
              : const Icon(Icons.circle_outlined),
          onTap: onTap,
          selected: row.isDefault,
        ),
        const Divider(height: 1),
      ],
    );
  }
}

class _FeaturedDevice extends StatelessWidget {
  const _FeaturedDevice({required this.device});

  final DeviceRowModel device;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;

    return DecoratedBox(
      decoration: BoxDecoration(
        color: const Color(0xFF111111),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    device.name,
                    style: textTheme.titleLarge?.copyWith(
                      color: Colors.white,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
                _StatusPill(label: device.status),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              device.detail,
              style: textTheme.bodyMedium?.copyWith(color: Colors.white70),
            ),
          ],
        ),
      ),
    );
  }
}

class _DeviceListItem extends StatelessWidget {
  const _DeviceListItem({required this.row});

  final DeviceRowModel row;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 20),
          child: Row(
            children: [
              _DeviceIcon(color: row.accentColor, icon: row.icon),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      row.name,
                      style: textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    Text(
                      row.detail,
                      style: textTheme.bodyMedium?.copyWith(
                        color: const Color(0xFF6F6F69),
                      ),
                    ),
                  ],
                ),
              ),
              Text(
                row.status,
                style: textTheme.labelLarge?.copyWith(
                  color: row.statusColor,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ],
          ),
        ),
        const Divider(height: 1),
      ],
    );
  }
}

class _DeviceIcon extends StatelessWidget {
  const _DeviceIcon({required this.color, required this.icon});

  final Color color;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(8),
      ),
      child: SizedBox.square(
        dimension: 36,
        child: Icon(icon, color: Colors.white, size: 18),
      ),
    );
  }
}

class _StatusPill extends StatelessWidget {
  const _StatusPill({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: const Color(0xFFFFCF33),
        borderRadius: BorderRadius.circular(18),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Text(
          label,
          style: Theme.of(context).textTheme.labelMedium?.copyWith(
            color: const Color(0xFF111111),
            fontWeight: FontWeight.w800,
          ),
        ),
      ),
    );
  }
}

class _SwitchingConnection extends StatelessWidget {
  const _SwitchingConnection();

  @override
  Widget build(BuildContext context) {
    return Semantics(
      liveRegion: true,
      child: const Padding(
        padding: EdgeInsets.only(bottom: 16),
        child: Text(garminConnectionSwitching),
      ),
    );
  }
}

class _EmptyDevices extends StatelessWidget {
  const _EmptyDevices({required this.presentation});

  final DevicesPresentation presentation;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border.all(color: const Color(0xFFE2E2DD)),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              presentation.emptyTitle,
              style: Theme.of(
                context,
              ).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800),
            ),
            const SizedBox(height: 8),
            Text(presentation.emptyMessage),
          ],
        ),
      ),
    );
  }
}

class _InlineMessage extends StatelessWidget {
  const _InlineMessage({required this.icon, required this.message});

  final IconData icon;
  final String message;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: const Color(0xFFFFF7F7),
        border: Border.all(color: const Color(0xFFF0B9BC)),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          children: [
            Icon(icon, color: const Color(0xFFD8444A)),
            const SizedBox(width: 10),
            Expanded(child: Text(message)),
          ],
        ),
      ),
    );
  }
}

class _GuidanceRow extends StatelessWidget {
  const _GuidanceRow({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Padding(
          padding: EdgeInsets.only(top: 7),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: Color(0xFF2F7D80),
              shape: BoxShape.circle,
            ),
            child: SizedBox.square(dimension: 8),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(child: Text(text)),
      ],
    );
  }
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Text(
      text,
      style: Theme.of(context).textTheme.labelMedium?.copyWith(
        color: const Color(0xFF2F7D80),
        fontWeight: FontWeight.w800,
        letterSpacing: 0,
      ),
    );
  }
}
