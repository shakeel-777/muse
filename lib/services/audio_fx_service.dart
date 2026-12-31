import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Hardware EQ preset definition (5-band millibel targets in -1200..+1200 mB).
class EqPreset {
  final String id;
  final String label;
  final List<int> bandMillibels;
  final int bassBoostStrength; // 0..1000

  const EqPreset({
    required this.id,
    required this.label,
    required this.bandMillibels,
    required this.bassBoostStrength,
  });

  static const List<EqPreset> studioPresets = [
    EqPreset(
      id: 'flat',
      label: 'Studio Flat',
      bandMillibels: [0, 0, 0, 0, 0],
      bassBoostStrength: 0,
    ),
    EqPreset(
      id: 'deep_bass',
      label: 'Deep Bass',
      bandMillibels: [550, 320, 0, 120, 220],
      bassBoostStrength: 550,
    ),
    EqPreset(
      id: 'vocal',
      label: 'Vocal Clarity',
      bandMillibels: [-150, 100, 420, 380, 120],
      bassBoostStrength: 0,
    ),
    EqPreset(
      id: 'late_night',
      label: 'Late Night',
      bandMillibels: [260, 140, -100, -180, -240],
      bassBoostStrength: 220,
    ),
    EqPreset(
      id: 'electronic',
      label: 'Electronic',
      bandMillibels: [420, 180, -80, 240, 460],
      bassBoostStrength: 380,
    ),
    EqPreset(
      id: 'acoustic',
      label: 'Acoustic',
      bandMillibels: [140, 200, 260, 180, 120],
      bassBoostStrength: 100,
    ),
  ];
}

class NativeEqState {
  final bool supported;
  final bool enabled;
  final int minLevel;
  final int maxLevel;
  final List<int> bandFreqsHz;
  final List<int> bandLevels;
  final int bassStrength;
  final String activePresetId;

  const NativeEqState({
    this.supported = false,
    this.enabled = false,
    this.minLevel = -1500,
    this.maxLevel = 1500,
    this.bandFreqsHz = const [60, 230, 910, 3600, 14000],
    this.bandLevels = const [0, 0, 0, 0, 0],
    this.bassStrength = 0,
    this.activePresetId = 'flat',
  });

  NativeEqState copyWith({
    bool? supported,
    bool? enabled,
    int? minLevel,
    int? maxLevel,
    List<int>? bandFreqsHz,
    List<int>? bandLevels,
    int? bassStrength,
    String? activePresetId,
  }) {
    return NativeEqState(
      supported: supported ?? this.supported,
      enabled: enabled ?? this.enabled,
      minLevel: minLevel ?? this.minLevel,
      maxLevel: maxLevel ?? this.maxLevel,
      bandFreqsHz: bandFreqsHz ?? this.bandFreqsHz,
      bandLevels: bandLevels ?? this.bandLevels,
      bassStrength: bassStrength ?? this.bassStrength,
      activePresetId: activePresetId ?? this.activePresetId,
    );
  }
}

/// Platform channel bridge to native Android Hardware Equalizer, BassBoost,
/// and runtime media/notification permissions. Gracefully no-ops on desktop.
class AudioFxService {
  static const MethodChannel _channel = MethodChannel(
    'io.github.shakeel777.muse/native_audio',
  );

  static Future<NativeEqState> loadAndApplySavedEq() async {
    NativeEqState state = const NativeEqState();
    try {
      final prefs = await SharedPreferences.getInstance();
      final savedEnabled = prefs.getBool('pref_eq_enabled') ?? false;
      final savedPreset = prefs.getString('pref_eq_preset') ?? 'flat';
      final savedBass = (prefs.getInt('pref_eq_bass') ?? 0).clamp(0, 1000);
      List<int> savedBands = const [0, 0, 0, 0, 0];
      final rawBands = prefs.getString('pref_eq_bands_json');
      if (rawBands != null && rawBands.isNotEmpty) {
        try {
          savedBands = (jsonDecode(rawBands) as List)
              .map((e) => (e as num).toInt())
              .toList();
        } catch (_) {}
      }

      if (!Platform.isAndroid) {
        return state.copyWith(
          supported: false,
          enabled: savedEnabled,
          activePresetId: savedPreset,
          bandLevels: savedBands,
          bassStrength: savedBass,
        );
      }

      // Avoid attaching a session-0 hardware Equalizer/BassBoost DSP on cold start
      // when the user has EQ turned off (preserves raw AudioFlinger headroom).
      if (!savedEnabled) {
        return state.copyWith(
          supported: true,
          enabled: false,
          activePresetId: savedPreset,
          bandLevels: savedBands,
          bassStrength: savedBass,
        );
      }

      final info = await _channel
          .invokeMapMethod<String, dynamic>('getEqInfo')
          .timeout(const Duration(seconds: 4));
      if (info == null || info['supported'] != true) {
        return state;
      }

      final freqs = (info['bandFreqsHz'] as List? ?? const [])
          .map((e) => (e as num).toInt())
          .toList();
      final hwLevels = (info['bandLevels'] as List? ?? const [])
          .map((e) => (e as num).toInt())
          .toList();
      final minL = (info['minLevel'] as num?)?.toInt() ?? -1500;
      final maxL = (info['maxLevel'] as num?)?.toInt() ?? 1500;

      final mergedBands = hwLevels.isEmpty
          ? savedBands
          : List<int>.generate(
              hwLevels.length,
              (i) => i < savedBands.length
                  ? savedBands[i].clamp(minL, maxL)
                  : hwLevels[i],
            );

      state = NativeEqState(
        supported: true,
        enabled: savedEnabled,
        minLevel: minL,
        maxLevel: maxL,
        bandFreqsHz: freqs.isNotEmpty ? freqs : state.bandFreqsHz,
        bandLevels: mergedBands,
        bassStrength: savedBass,
        activePresetId: savedPreset,
      );

      if (savedEnabled) {
        await applyFullState(state);
      }
      return state;
    } catch (_) {
      return state;
    }
  }

  static Future<void> applyFullState(NativeEqState state) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('pref_eq_enabled', state.enabled);
      await prefs.setString('pref_eq_preset', state.activePresetId);
      await prefs.setInt('pref_eq_bass', state.bassStrength);
      await prefs.setString('pref_eq_bands_json', jsonEncode(state.bandLevels));
    } catch (_) {}

    if (!Platform.isAndroid || !state.supported) return;
    try {
      if (state.enabled) {
        await _channel
            .invokeMethod('applyPreset', {
              'levels': state.bandLevels,
              'bass': state.bassStrength,
            })
            .timeout(const Duration(seconds: 4));
      }
      await _channel
          .invokeMethod('setEqEnabled', {'enabled': state.enabled})
          .timeout(const Duration(seconds: 4));
    } catch (_) {}
  }

  /// Requests Android runtime audio-read permission (READ_MEDIA_AUDIO on API 33+,
  /// READ_EXTERNAL_STORAGE on <=32) before scanning custom local folders.
  static Future<bool> requestAudioPermission() async {
    if (!Platform.isAndroid) return true;
    try {
      final granted = await _channel
          .invokeMethod<bool>('requestAudioPermission')
          .timeout(const Duration(seconds: 30), onTimeout: () => false);
      return granted == true;
    } catch (_) {
      return false;
    }
  }

  /// Requests Android 13+ POST_NOTIFICATIONS permission so media controls remain visible.
  static Future<bool> requestNotificationPermission() async {
    if (!Platform.isAndroid) return true;
    try {
      final granted = await _channel
          .invokeMethod<bool>('requestNotificationPermission')
          .timeout(const Duration(seconds: 20), onTimeout: () => false);
      return granted == true;
    } catch (_) {
      return false;
    }
  }

  /// Acquires/releases Android CPU PartialWakeLock + WiFiLock strictly while
  /// audio is actively playing or buffering so screen-off playback never stalls.
  static Future<bool> setPlaybackWakeLock(bool active) async {
    if (!Platform.isAndroid) return true;
    try {
      final ok = await _channel
          .invokeMethod<bool>('setPlaybackWakeLock', {'active': active})
          .timeout(const Duration(seconds: 3));
      return ok == true;
    } catch (_) {
      return false;
    }
  }
}
