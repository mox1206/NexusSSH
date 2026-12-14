import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:nexus_ssh/src/models/ssh_models.dart';
import 'package:nexus_ssh/src/rust/ssh_bridge.dart';
import 'package:nexus_ssh/src/security/biometric_auth_service.dart';

/// Dedicated controller for App Lock passcode/biometric state, background
/// privacy shield, and auto-lock timeout timers.
class AppLockController extends ChangeNotifier {
  AppLockController({
    required this.backend,
    required this.biometricService,
    required this.onUnlocked,
  });

  final AppLockBackend backend;
  final BiometricAuthService biometricService;
  final VoidCallback onUnlocked;

  AppLockConfig _config = const AppLockConfig();
  BiometricCapability _biometricCapability = BiometricCapability.unsupported;
  bool _isLocked = false;
  bool _privacyShieldActive = false;
  DateTime? _backgroundedAt;
  Timer? _autoLockTimer;
  bool _authenticatingBiometrics = false;
  bool _disposed = false;

  AppLockConfig get config => _config;
  BiometricCapability get biometricCapability => _biometricCapability;
  bool get isLocked => _isLocked || _autoLockExpired;
  bool get privacyShieldActive => _privacyShieldActive;
  bool get canUseBiometricsForUnlock =>
      _config.enabled &&
      _config.biometricsEnabled &&
      _biometricCapability.supported;

  bool get _autoLockExpired {
    final backgroundedAt = _backgroundedAt;
    final minutes = _config.autoLockMinutes;
    return _config.enabled &&
        backgroundedAt != null &&
        minutes >= 0 &&
        DateTime.now().difference(backgroundedAt) >= Duration(minutes: minutes);
  }

  Future<void> initialize() async {
    _config = await backend.getAppLockConfig();
    _biometricCapability = await biometricService.checkCapability();
    if (_config.enabled && _config.lockOnStartup) {
      _isLocked = true;
    }
  }

  void onAppLifecycleChanged(AppLifecycleState state) {
    if (!_config.enabled) {
      if (_privacyShieldActive) {
        _privacyShieldActive = false;
        _safeNotify();
      }
      return;
    }

    if (_authenticatingBiometrics) {
      // System Face ID / Touch ID / Windows Hello dialog briefly triggers `inactive`
      return;
    }

    switch (state) {
      case AppLifecycleState.inactive:
      case AppLifecycleState.paused:
      case AppLifecycleState.hidden:
        enterBackground();
      case AppLifecycleState.resumed:
        var changed = false;
        if (_privacyShieldActive) {
          _privacyShieldActive = false;
          changed = true;
        }
        if (checkAutoLockOnResume(notify: false)) {
          changed = true;
        }
        if (changed) _safeNotify();
      case AppLifecycleState.detached:
        break;
    }
  }

  void enterBackground() {
    if (!_config.enabled || _backgroundedAt != null) return;
    _backgroundedAt = DateTime.now();
    _privacyShieldActive = true;
    _scheduleAutoLock();
    _safeNotify();
  }

  void _scheduleAutoLock() {
    _autoLockTimer?.cancel();
    _autoLockTimer = null;
    final backgroundedAt = _backgroundedAt;
    final minutes = _config.autoLockMinutes;
    if (!_config.enabled ||
        _isLocked ||
        backgroundedAt == null ||
        minutes < 0) {
      return;
    }
    final remaining = backgroundedAt
        .add(Duration(minutes: minutes))
        .difference(DateTime.now());
    if (remaining <= Duration.zero) {
      _isLocked = true;
    } else {
      _autoLockTimer = Timer(remaining, () {
        _autoLockTimer = null;
        _isLocked = true;
        _safeNotify();
      });
    }
  }

  void _clearBackgroundLock() {
    _autoLockTimer?.cancel();
    _autoLockTimer = null;
    _backgroundedAt = null;
  }

  bool checkAutoLockOnResume({bool notify = true}) {
    final needsLock = !_isLocked && _autoLockExpired;
    _clearBackgroundLock();
    if (needsLock) {
      _isLocked = true;
      if (notify) _safeNotify();
    }
    return needsLock;
  }

  void lockNow() {
    if (!_config.enabled || _isLocked) return;
    _isLocked = true;
    _privacyShieldActive = false;
    _clearBackgroundLock();
    _safeNotify();
  }

  Future<bool> unlockWithPasscode(String passcode) async {
    final ok = await backend.verifyAppLockPasscode(passcode);
    if (ok) {
      _isLocked = false;
      _privacyShieldActive = false;
      _clearBackgroundLock();
      _safeNotify();
      onUnlocked();
    }
    return ok;
  }

  Future<BiometricAuthOutcome> unlockWithBiometrics({
    String reason = '验证身份以解锁 Nexus SSH',
  }) async {
    if (!canUseBiometricsForUnlock) {
      return const BiometricAuthOutcome(
        succeeded: false,
        errorMessage: '未启用或不支持生物识别',
      );
    }
    _authenticatingBiometrics = true;
    try {
      final outcome = await biometricService.authenticate(reason: reason);
      if (outcome.succeeded) {
        _isLocked = false;
        _privacyShieldActive = false;
        _clearBackgroundLock();
        _safeNotify();
        onUnlocked();
      }
      return outcome;
    } finally {
      _authenticatingBiometrics = false;
    }
  }

  Future<BiometricAuthOutcome> verifyBiometricsForSensitiveAction(
    String reason,
  ) async {
    if (!_biometricCapability.supported) {
      return const BiometricAuthOutcome(
        succeeded: false,
        errorMessage: '当前设备不支持生物识别',
      );
    }
    _authenticatingBiometrics = true;
    try {
      return await biometricService.authenticate(reason: reason);
    } finally {
      _authenticatingBiometrics = false;
    }
  }

  Future<AppLockConfig> enableOrChangeAppLock({
    required String passcode,
    required bool biometricsEnabled,
    required bool lockOnStartup,
    required int autoLockMinutes,
  }) async {
    final saved = await backend.setAppLockPasscode(
      passcode: passcode,
      biometricsEnabled: biometricsEnabled,
      lockOnStartup: lockOnStartup,
      autoLockMinutes: autoLockMinutes,
    );
    _config = saved;
    _scheduleAutoLock();
    _safeNotify();
    return saved;
  }

  Future<AppLockConfig> updateSettings({
    required bool biometricsEnabled,
    required bool lockOnStartup,
    required int autoLockMinutes,
  }) async {
    final saved = await backend.updateAppLockSettings(
      biometricsEnabled: biometricsEnabled,
      lockOnStartup: lockOnStartup,
      autoLockMinutes: autoLockMinutes,
    );
    _config = saved;
    _scheduleAutoLock();
    _safeNotify();
    return saved;
  }

  Future<AppLockConfig> disable({
    String currentPasscode = '',
    bool bypassVerified = false,
  }) async {
    final saved = await backend.disableAppLock(
      currentPasscode: currentPasscode,
      bypassVerified: bypassVerified,
    );
    _config = saved;
    _isLocked = false;
    _privacyShieldActive = false;
    _clearBackgroundLock();
    _safeNotify();
    onUnlocked();
    return saved;
  }

  void _safeNotify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _autoLockTimer?.cancel();
    _autoLockTimer = null;
    super.dispose();
  }
}
