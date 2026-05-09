import 'dart:convert';
import 'dart:typed_data';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';
import '../crypto/double_ratchet.dart';

// Persists ratchet state per conversation
// Key format: ratchet_{serverId}_{peerId}
class RatchetStorage {
  static const _prefix = 'ratchet_';

  static String _key(String serverId, String peerId) =>
      '$_prefix${serverId}_$peerId';

  // Save ratchet state — called after every encrypt/decrypt
  static Future<void> save(
      String serverId, String peerId, RatchetState state) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final json = state.toJson();

      // Also save DH ratchet keypair if present
      if (state.dhRatchetKeyPair != null) {
        final privBytes =
            await state.dhRatchetKeyPair!.extractPrivateKeyBytes();
        final pubKey = await state.dhRatchetKeyPair!.extractPublicKey();
        json['dh_priv'] = base64.encode(privBytes);
        json['dh_pub'] = base64.encode(pubKey.bytes);
      }
      if (state.dhRemotePublicKey != null) {
        json['dh_remote_pub'] = base64.encode(state.dhRemotePublicKey!.bytes);
      }

      await prefs.setString(_key(serverId, peerId), jsonEncode(json));
      debugPrint('[RATCHET] saved state for $peerId');
    } catch (e) {
      debugPrint('[RATCHET] save error: $e');
    }
  }

  // Load ratchet state — returns null if no state exists yet
  static Future<RatchetState?> load(
      String serverId, String peerId) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_key(serverId, peerId));
      if (raw == null) return null;

      final json = jsonDecode(raw) as Map<String, dynamic>;
      final state = RatchetState.fromJson(json);

      // Restore DH ratchet keypair
      if (json['dh_priv'] != null) {
        final privBytes = base64.decode(json['dh_priv'] as String);
        state.dhRatchetKeyPair = await X25519().newKeyPairFromSeed(privBytes);
      }
      if (json['dh_remote_pub'] != null) {
        final pubBytes = base64.decode(json['dh_remote_pub'] as String);
        state.dhRemotePublicKey = SimplePublicKey(
          pubBytes,
          type: KeyPairType.x25519,
        );
      }

      debugPrint('[RATCHET] loaded state for $peerId');
      return state;
    } catch (e) {
      debugPrint('[RATCHET] load error: $e');
      return null;
    }
  }

  // Check if ratchet session exists
  static Future<bool> exists(String serverId, String peerId) async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.containsKey(_key(serverId, peerId));
  }

  // Delete ratchet state — on member leave or wipe
  static Future<void> delete(String serverId, String peerId) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_key(serverId, peerId));
    debugPrint('[RATCHET] deleted state for $peerId');
  }

  // Delete all ratchet states for a server
  static Future<void> deleteAll(String serverId) async {
    final prefs = await SharedPreferences.getInstance();
    final keys = prefs.getKeys()
        .where((k) => k.startsWith('${_prefix}${serverId}_'))
        .toList();
    for (final k in keys) {
      await prefs.remove(k);
    }
    debugPrint('[RATCHET] deleted all states for server $serverId');
  }
}