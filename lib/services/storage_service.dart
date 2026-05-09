import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:crypto/crypto.dart';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import '../models/server.dart';

class StorageService {
  static const _keyTheme = 'theme_dark';
  static const _keyAutoLock = 'auto_lock';
  static const _keyServers = 'servers_list';
  static const _keyActiveServerId = 'active_server_id';
  static const _keyPendingRequests = 'pending_requests';
  static const _keyIncomingRequests = 'incoming_join_requests'; // founder-side persisted payloads

  // Legacy keys
  static const _keyServerUrl = 'server_url';
  static const _keyDisplayName = 'display_name';

  static const _secureStorage = FlutterSecureStorage(
    aOptions: AndroidOptions(encryptedSharedPreferences: true),
  );
  static const _keyPin = 'app_pin';

  // ─── Theme ───
  static Future<void> saveTheme(bool isDark) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_keyTheme, isDark);
  }

  static Future<bool> getTheme() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_keyTheme) ?? true;
  }

  // ─── Auto lock ───
  static Future<void> saveAutoLock(int seconds) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_keyAutoLock, seconds);
  }

  static Future<int> getAutoLock() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getInt(_keyAutoLock) ?? 30;
  }

  // ─── Multi server storage ───
  static Future<List<Server>> getServers() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_keyServers);
    if (raw == null) return [];
    final list = jsonDecode(raw) as List;
    debugPrint('[STORAGE] getServers: ${list.length} servers');
    return list.map((e) => Server.fromJson(e)).toList();
  }

  static Future<void> saveServers(List<Server> servers) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = jsonEncode(servers.map((s) => s.toJson()).toList());
    await prefs.setString(_keyServers, raw);
    debugPrint('[STORAGE] saveServers: ${servers.length} servers saved');
  }

  static Future<void> addServer(Server server) async {
    final servers = await getServers();
    final exists = servers.any((s) => s.id == server.id);
    if (exists) {
      debugPrint('[STORAGE] addServer: server already exists, skipping');
      return;
    }
    servers.add(server);
    await saveServers(servers);
    debugPrint('[STORAGE] addServer: added server, total=${servers.length}');
  }

  static Future<void> removeServer(String serverId) async {
    final servers = await getServers();
    final before = servers.length;
    servers.removeWhere((s) => s.id == serverId);
    await saveServers(servers);
    debugPrint('[STORAGE] removeServer: removed ${before - servers.length} server(s)');
    final activeId = await getActiveServerId();
    if (activeId == serverId) {
      await clearActiveServer();
      debugPrint('[STORAGE] removeServer: cleared active server');
    }
  }

  static Future<void> updateServer(Server updated) async {
    final servers = await getServers();
    final idx = servers.indexWhere((s) => s.id == updated.id);
    if (idx != -1) {
      servers[idx] = updated;
      await saveServers(servers);
      debugPrint('[STORAGE] updateServer: updated at index $idx');
    } else {
      debugPrint('[STORAGE] updateServer: server not found');
    }
  }

  static Future<Server?> getServerById(String id) async {
    final servers = await getServers();
    try {
      final server = servers.firstWhere((s) => s.id == id);
      debugPrint('[STORAGE] getServerById: found');
      return server;
    } catch (_) {
      debugPrint('[STORAGE] getServerById: not found');
      return null;
    }
  }

  static Future<bool> hasServers() async {
    final servers = await getServers();
    return servers.isNotEmpty;
  }

  // ─── Pending join requests (joiner side — waiting screen) ───
  // Stores requestId string per serverId so joiner can resume waiting screen

  static Future<void> savePendingRequest({
    required String serverId,
    required String requestId,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_keyPendingRequests);
    final map = raw != null
        ? Map<String, String>.from(jsonDecode(raw))
        : <String, String>{};
    map[serverId] = requestId;
    await prefs.setString(_keyPendingRequests, jsonEncode(map));
    debugPrint('[STORAGE] savePendingRequest: saved for server');
  }

  static Future<String?> getPendingRequest(String serverId) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_keyPendingRequests);
    if (raw == null) return null;
    final map = Map<String, String>.from(jsonDecode(raw));
    final requestId = map[serverId];
    debugPrint('[STORAGE] getPendingRequest: ${requestId != null ? 'found' : 'not found'}');
    return requestId;
  }

  static Future<void> removePendingRequest(String serverId) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_keyPendingRequests);
    if (raw == null) return;
    final map = Map<String, String>.from(jsonDecode(raw));
    map.remove(serverId);
    await prefs.setString(_keyPendingRequests, jsonEncode(map));
    debugPrint('[STORAGE] removePendingRequest: removed');
  }

  // ─── Incoming JOIN_REQUEST payloads (founder side — approval screen) ───
  // Stores full payload list per serverId so requests survive navigation

  static Future<List<Map<String, dynamic>>> getIncomingRequests(
      String serverId) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    final raw = prefs.getString(_keyIncomingRequests);
    if (raw == null) return [];
    final map = jsonDecode(raw) as Map<String, dynamic>;
    final list = map[serverId] as List<dynamic>? ?? [];
    debugPrint('[STORAGE] getIncomingRequests: ${list.length} for server $serverId');
    return list.map((e) => Map<String, dynamic>.from(e)).toList();
  }

  static Future<void> addIncomingRequest({
    required String serverId,
    required Map<String, dynamic> payload,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_keyIncomingRequests);
    final map = raw != null
        ? Map<String, dynamic>.from(jsonDecode(raw))
        : <String, dynamic>{};
    final list = (map[serverId] as List<dynamic>? ?? [])
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
    // Avoid duplicates by request_id
    final exists = list.any((r) => r['request_id'] == payload['request_id']);
    if (!exists) {
      list.add(payload);
      map[serverId] = list;
      await prefs.setString(_keyIncomingRequests, jsonEncode(map));
      debugPrint('[STORAGE] addIncomingRequest: saved request_id=${payload['request_id']}');
    } else {
      debugPrint('[STORAGE] addIncomingRequest: duplicate, skipping');
    }
  }

  static Future<void> removeIncomingRequest({
    required String serverId,
    required String requestId,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_keyIncomingRequests);
    if (raw == null) return;
    final map = Map<String, dynamic>.from(jsonDecode(raw));
    final list = (map[serverId] as List<dynamic>? ?? [])
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
    list.removeWhere((r) => r['request_id'] == requestId);
    map[serverId] = list;
    await prefs.setString(_keyIncomingRequests, jsonEncode(map));
    debugPrint('[STORAGE] removeIncomingRequest: removed $requestId');
  }

  static Future<void> clearIncomingRequests(String serverId) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_keyIncomingRequests);
    if (raw == null) return;
    final map = Map<String, dynamic>.from(jsonDecode(raw));
    map.remove(serverId);
    await prefs.setString(_keyIncomingRequests, jsonEncode(map));
    debugPrint('[STORAGE] clearIncomingRequests: cleared for server $serverId');
  }

  // ─── Active server ───
  static Future<void> setActiveServerId(String id) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_keyActiveServerId, id);
  }

  static Future<String?> getActiveServerId() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_keyActiveServerId);
  }

  static Future<Server?> getActiveServer() async {
    final id = await getActiveServerId();
    if (id == null) return null;
    return getServerById(id);
  }

  static Future<void> clearActiveServer() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_keyActiveServerId);
  }

  // ─── Legacy support ───
  static Future<void> saveServerUrl(String url) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_keyServerUrl, url);
  }

  static Future<String?> getServerUrl() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_keyServerUrl);
  }

  static Future<void> saveDisplayName(String name) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_keyDisplayName, name);
  }

  static Future<String?> getDisplayName() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_keyDisplayName);
  }

  // ─── Secure PIN storage ───
  static String _hashPin(String pin) {
    final salted = 'securechat_pin_$pin';
    final bytes = utf8.encode(salted);
    return sha256.convert(bytes).toString();
  }

  static Future<void> savePin(String pin) async {
    final hashed = _hashPin(pin);
    await _secureStorage.write(key: _keyPin, value: hashed);
  }

  static Future<bool> verifyPin(String pin) async {
    final stored = await _secureStorage.read(key: _keyPin);
    if (stored == null) return false;
    return stored == _hashPin(pin);
  }

  static Future<bool> hasPin() async {
    final stored = await _secureStorage.read(key: _keyPin);
    return stored != null;
  }

  static Future<void> deletePin() async {
    await _secureStorage.delete(key: _keyPin);
  }

  // ─── Nuclear option ───
  static Future<void> wipeAll() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.clear();
    await _secureStorage.deleteAll();
    debugPrint('[STORAGE] wipeAll: complete');
  }
}