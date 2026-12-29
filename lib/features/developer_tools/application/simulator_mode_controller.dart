import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../devices/domain/garmin_transport.dart';
import '../../garmin_bridge/garmin_transport_mode_gateway.dart';

class SimulatorModeController extends ChangeNotifier {
  SimulatorModeController(this._gateway) {
    _subscription = _gateway.stateUpdates.listen(
      (state) {
        _eventRevision++;
        _applyState(state);
        notifyListeners();
      },
      onError: (Object error) {
        _error = _modeError(error);
        notifyListeners();
      },
    );
    unawaited(load());
  }

  final GarminTransportModeGateway _gateway;
  late final StreamSubscription<GarminTransportState> _subscription;
  GarminTransportState? _state;
  GarminTransportError? _error;
  int _eventRevision = 0;
  bool _hasLoaded = false;
  bool _isLoading = false;
  bool _isApplying = false;
  bool _disposed = false;

  bool get isEnabled =>
      hasSelection && _state?.session.mode == GarminConnectionMode.tethered;
  bool get hasSelection => _hasLoaded;
  bool get isLoading => _isLoading;
  bool get isSwitching => _isApplying || (_state?.isTransitioning ?? false);
  bool get canChange => hasSelection && !isLoading && !isSwitching;
  GarminTransportError? get error => _error;

  Future<void> load() async {
    if (_isLoading) return;
    _isLoading = true;
    _error = null;
    final eventRevision = _eventRevision;
    notifyListeners();
    try {
      final state = await _gateway.getState();
      if (!_disposed) {
        _hasLoaded = true;
        if (eventRevision == _eventRevision) _applyState(state);
      }
    } on Object catch (error) {
      if (!_disposed) _error = _modeError(error);
    } finally {
      _isLoading = false;
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> setEnabled(bool enabled) async {
    if (!canChange || enabled == isEnabled) return;
    _isApplying = true;
    _error = null;
    notifyListeners();
    try {
      final mode = enabled
          ? GarminConnectionMode.tethered
          : GarminConnectionMode.wireless;
      final state = await _gateway.setMode(mode);
      if (!_disposed) _applyState(state);
    } on Object catch (error) {
      if (!_disposed) _error = _modeError(error);
    } finally {
      _isApplying = false;
      if (!_disposed) notifyListeners();
    }
  }

  void _applyState(GarminTransportState state) {
    if (state.session.generation < (_state?.session.generation ?? 0)) return;
    _state = state;
    _error = state.error;
  }

  static GarminTransportError _modeError(Object error) {
    return error is GarminTransportError
        ? error
        : const GarminTransportError(
            GarminTransportErrorCode.nativeFailure,
            'Could not read or change the Garmin connection.',
          );
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(_subscription.cancel());
    super.dispose();
  }
}
