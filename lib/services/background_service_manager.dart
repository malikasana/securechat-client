import 'dart:async';
import 'dart:convert';
import 'package:flutter_background_service/flutter_background_service.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../crypto/rsa_handler.dart';
import '../models/server.dart';
import '../services/storage_service.dart';

class BackgroundServiceManager {
  static BackgroundServiceManager? _instance;
  static BackgroundServiceManager get instance =>
      _instance ??= BackgroundServiceManager._();
  BackgroundServiceManager._();

  final _service = FlutterBackgroundService();
  final Map<String, StreamSubscription> _subs = {};
  final Map<String, Function(String channelId)> _onNewMessage = {};

  Function(String serverId, Map<String, dynamic> payload)? onJoinRequest;

  // Called when HomeScreen opens.
  // Tells bg isolate to pause its WS connections (foreground takes over),
  // then drains anything queued while app was closed.
  Future<List<Map<String, dynamic>>> appForegrounded(String serverId) async {
    debugPrint('[BGM] app foregrounded for $serverId');
    final isRunning = await _service.isRunning();
    if (isRunning) {
      _service.invoke('pause', {});
    }
    _setupListeners();
    return drainServerQueue(serverId);
  }

  // Called when HomeScreen disposes (app going to background).
  // Sends fresh connect events for all servers so the bg isolate has
  // the current server list and valid auth tokens, then connects.
  // We use 'connect' (not 'resume') because on first run the bg isolate
  // booted before the server was saved, so its connections map is empty.
  Future<void> appBackgrounded() async {
    debugPrint('[BGM] app backgrounded, sending connects to bg isolate');
    final isRunning = await _service.isRunning();
    if (!isRunning) {
      await _service.startService();
      await Future.delayed(const Duration(milliseconds: 500));
    }

    final servers = await StorageService.getServers();
    for (final server in servers) {
      final timestamp = DateTime.now().millisecondsSinceEpoch.toString();
      final signature = RsaHandler.sign(
          server.memberId + timestamp, server.rsaPrivateKey);
      final authToken = jsonEncode({
        'member_id': server.memberId,
        'signature': signature,
        'timestamp': timestamp,
      });
      _service.invoke('connect', {
        'server_id': server.id,
        'server_url': server.url,
        'member_id': server.memberId,
        'auth_token': authToken,
      });
    }
    debugPrint('[BGM] sent ${servers.length} connect events to bg isolate');
  }

  // Connect or re-authenticate a specific server in bg service.
  Future<void> connectServer(Server server) async {
    debugPrint('[BGM] connectServer: ${server.name}');
    final isRunning = await _service.isRunning();
    if (!isRunning) {
      await _service.startService();
      await Future.delayed(const Duration(milliseconds: 500));
    }

    final timestamp = DateTime.now().millisecondsSinceEpoch.toString();
    final signature = RsaHandler.sign(
        server.memberId + timestamp, server.rsaPrivateKey);
    final authToken = jsonEncode({
      'member_id': server.memberId,
      'signature': signature,
      'timestamp': timestamp,
    });

    _service.invoke('connect', {
      'server_id': server.id,
      'server_url': server.url,
      'member_id': server.memberId,
      'auth_token': authToken,
    });
  }

  void disconnectServer(String serverId) {
    _service.invoke('disconnect', {'server_id': serverId});
    debugPrint('[BGM] disconnect invoked for $serverId');
  }

  Future<void> stopAll() async {
    _service.invoke('stop', {});
    for (final sub in _subs.values) sub.cancel();
    _subs.clear();
    _onNewMessage.clear();
    debugPrint('[BGM] all stopped');
  }

  void setNewMessageCallback(
      String serverId, Function(String channelId) callback) {
    _onNewMessage[serverId] = callback;
  }

  void clearNewMessageCallback(String serverId) {
    _onNewMessage.remove(serverId);
  }

  // Read queued messages directly from SharedPreferences.
  // prefs.reload() forces the main isolate to see what the bg isolate wrote.
  Future<List<Map<String, dynamic>>> drainServerQueue(String serverId) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();

      final raw = prefs.getString('bg_queued_payloads');
      if (raw == null) return [];

      final map          = Map<String, dynamic>.from(jsonDecode(raw));
      final all          = <Map<String, dynamic>>[];
      final keysToRemove = <String>[];

      for (final key in map.keys) {
        if (key.startsWith('$serverId:')) {
          final channelId = key.substring(serverId.length + 1);
          final list = (map[key] as List<dynamic>)
              .map((e) {
                final p = Map<String, dynamic>.from(e);
                p['channel_id'] = channelId;
                return p;
              })
              .toList();
          all.addAll(list);
          keysToRemove.add(key);
        }
      }

      for (final k in keysToRemove) map.remove(k);

      if (map.isEmpty) {
        await prefs.remove('bg_queued_payloads');
      } else {
        await prefs.setString('bg_queued_payloads', jsonEncode(map));
      }

      debugPrint('[BGM] drained ${all.length} queued payloads for $serverId');
      return all;
    } catch (e) {
      debugPrint('[BGM] drainServerQueue error: $e');
      return [];
    }
  }

  void _setupListeners() {
    _subs['newMessage']?.cancel();
    _subs['newMessage'] = _service.on('newMessage').listen((data) {
      if (data == null) return;
      final serverId  = data['server_id']  as String? ?? '';
      final channelId = data['channel_id'] as String? ?? '';
      debugPrint('[BGM] new message notify: $serverId / $channelId');
      _onNewMessage[serverId]?.call(channelId);
    });

    _subs['joinRequest']?.cancel();
    _subs['joinRequest'] = _service.on('joinRequest').listen((data) {
      if (data == null) return;
      final serverId = data['server_id'] as String? ?? '';
      final payload  = Map<String, dynamic>.from(
          data['payload'] as Map? ?? {});
      debugPrint('[BGM] join request live notify: $serverId');
      onJoinRequest?.call(serverId, payload);
    });

    _subs['authFailed']?.cancel();
    _subs['authFailed'] = _service.on('authFailed').listen((data) {
      if (data == null) return;
      debugPrint('[BGM] auth failed for ${data['server_id']}');
    });
  }

  Future<bool> get isRunning => _service.isRunning();
}