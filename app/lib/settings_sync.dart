import 'dart:convert';

/// Helpers for settings sync between devices.
class SettingsSync {
  /// The settings that changed on this device since [snapshot] (the copy it
  /// last synced with the server), each with the value it had in the
  /// snapshot (null when it wasn't set). The server applies only these when
  /// it has a newer copy than this device has seen, so a device that missed
  /// another device's change (a newer addon list) can't put its old values
  /// back.
  static Map<String, dynamic> changedSince(Map<String, dynamic> snapshot, Map<String, dynamic> current) {
    final out = <String, dynamic>{};
    for (final k in {...snapshot.keys, ...current.keys}) {
      if (jsonEncode(snapshot[k]) != jsonEncode(current[k])) out[k] = snapshot[k];
    }
    return out;
  }

  /// A saved snapshot (JSON text) back as a map; null if missing or broken.
  static Map<String, dynamic>? readSnapshot(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    try {
      final v = jsonDecode(raw);
      return v is Map ? Map<String, dynamic>.from(v) : null;
    } catch (_) {
      return null;
    }
  }
}
