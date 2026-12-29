import 'package:flutter/material.dart';

import '../../garmin_bridge/garmin_transport_mode_gateway.dart';
import '../application/simulator_mode_controller.dart';

class DeveloperToolsScreen extends StatefulWidget {
  const DeveloperToolsScreen({required this.modeGateway, super.key});

  final GarminTransportModeGateway modeGateway;

  @override
  State<DeveloperToolsScreen> createState() => _DeveloperToolsScreenState();
}

class _DeveloperToolsScreenState extends State<DeveloperToolsScreen> {
  late final _controller = SimulatorModeController(widget.modeGateway);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Developer Tools')),
      body: ListenableBuilder(
        listenable: _controller,
        builder: (context, _) {
          final progress = _controller.isSwitching
              ? 'Switching Garmin connection…'
              : _controller.isLoading
              ? 'Loading Garmin connection…'
              : null;
          final error = _controller.error;
          return ListView(
            padding: const EdgeInsets.fromLTRB(24, 12, 24, 24),
            children: [
              SwitchListTile.adaptive(
                contentPadding: EdgeInsets.zero,
                title: const Text('Connect IQ Simulator'),
                subtitle: const Text(
                  'Connect to the Garmin simulator over ADB',
                ),
                value: _controller.isEnabled,
                onChanged: _controller.canChange
                    ? _controller.setEnabled
                    : null,
              ),
              if (progress != null) ...[
                const SizedBox(height: 12),
                LinearProgressIndicator(semanticsLabel: progress),
                const SizedBox(height: 8),
                Text(progress),
              ],
              if (error != null) ...[
                const SizedBox(height: 12),
                Semantics(
                  liveRegion: true,
                  child: Text(
                    error.message,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
                if (!_controller.hasSelection && !_controller.isLoading)
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: TextButton(
                      onPressed: _controller.load,
                      child: const Text('Retry'),
                    ),
                  ),
              ],
            ],
          );
        },
      ),
    );
  }
}
