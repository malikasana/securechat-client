import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter_background_service/flutter_background_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:web_socket_channel/web_socket_channel.dart';
import 'package:pointycastle/pointycastle.dart';
import 'package:pointycastle/asymmetric/api.dart';
import 'package:pointycastle/signers/rsa_signer.dart';
import 'package:pointycastle/digests/sha256.dart';
import 'package:pointycastle/asn1/asn1_parser.dart';
import 'package:pointycastle/asn1/primitives/asn1_sequence.dart';
import 'package:pointycastle/asn1/primitives/asn1_integer.dart';

const String kQueuedPayloads       = 'bg_queued_payloads';
const String kIncomingJoinRequests = 'incoming_join_requests';
const String _keyServers           = 'servers_list';

Future<void> initializeBackgroundService() async {
  final service = FlutterBackgroundService();
  await service.configure(
    androidConfiguration: AndroidConfiguration(
      onStart: onServiceStart,
      autoStart: true,          // survive app close
      isForegroundMode: true,
      notificationChannelId: 'securechat_bg',
      initialNotificationTitle: 'SecureChat',
      initialNotificationContent: 'Listening for messages...',
      foregroundServiceNotificationId: 888,
    ),
    iosConfiguration: IosConfiguration(
      autoStart: false,
      onForeground: onServiceStart,
      onBackground: (_) async => true,
    ),
  );
}

class _ServerConnection {
  final String serverId;
  final String serverUrl;
  final String memberId;
  String authToken;
  WebSocketChannel? channel;
  Timer? pingTimer;
  bool disposed = false;

  _ServerConnection({
    required this.serverId,
    required this.serverUrl,
    required this.memberId,
    required this.authToken,
  });
}

@pragma('vm:entry-point')
void onServiceStart(ServiceInstance service) async {
  if (service is AndroidServiceInstance) {
    service.on('setAsForeground').listen((_) => service.setAsForegroundService());
    service.on('setAsBackground').listen((_) => service.setAsBackgroundService());
  }

  final Map<String, _ServerConnection> connections = {};
  bool paused = false;

  // Boot: connect all known servers
  await _bootConnectAll(service, connections);

  // ── App foregrounded: drop all WS connections ──
  // The foreground WebSocketService takes over. We keep server configs in
  // memory so we can reconnect cleanly when app is backgrounded.
  service.on('pause').listen((_) {
    if (paused) return;
    paused = true;
    bgLog('paused — dropping all WS connections (app foregrounded)');
    for (final conn in connections.values) {
      conn.pingTimer?.cancel();
      conn.channel?.sink.close();
      conn.channel = null;
      // Keep conn in map so resume can reconnect using same config
    }
  });

  // ── App backgrounded: reconnect all servers with fresh auth tokens ──
  // Must re-sign because the boot token expired after 60 seconds.
  service.on('resume').listen((_) async {
    paused = false;
    bgLog('resumed — reconnecting all servers (app backgrounded)');
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      final raw = prefs.getString(_keyServers);
      if (raw == null) return;
      final list = jsonDecode(raw) as List;
      for (final item in list) {
        final server        = Map<String, dynamic>.from(item);
        final serverId      = server['id']              as String? ?? '';
        final rsaPrivateKey = server['rsa_private_key'] as String? ?? '';
        final memberId      = server['member_id']       as String? ?? '';
        final conn          = connections[serverId];
        if (conn == null || rsaPrivateKey.isEmpty) continue;
        // Re-sign with current timestamp
        final timestamp = DateTime.now().millisecondsSinceEpoch.toString();
        final signature = _signRsa(memberId + timestamp, rsaPrivateKey);
        if (signature == null) {
          bgLog('resume: signing failed for $serverId');
          continue;
        }
        conn.authToken = jsonEncode({
          'member_id': memberId,
          'signature': signature,
          'timestamp': timestamp,
        });
        conn.disposed = false;
        _connectServer(service, conn, connections, isPaused: () => paused);
        bgLog('resume: reconnecting $serverId with fresh token');
      }
    } catch (e) {
      bgLog('resume error: $e');
    }
  });

  // ── New server added / auth refresh (only used for new servers now) ──
  service.on('connect').listen((data) async {
    if (data == null) return;
    final serverId  = data['server_id']  as String;
    final serverUrl = data['server_url'] as String;
    final memberId  = data['member_id']  as String;
    final authToken = data['auth_token'] as String;

    bgLog('connect: $serverId (paused=$paused)');

    final existing = connections[serverId];
    if (existing != null) {
      existing.disposed = true;
      existing.pingTimer?.cancel();
      existing.channel?.sink.close();
    }

    final conn = _ServerConnection(
      serverId: serverId,
      serverUrl: serverUrl,
      memberId: memberId,
      authToken: authToken,
    );
    connections[serverId] = conn;

    // Only actually connect if not paused (app not open)
    if (!paused) {
      _connectServer(service, conn, connections, isPaused: () => paused);
    }
  });

  service.on('disconnect').listen((data) {
    if (data == null) return;
    final serverId = data['server_id'] as String;
    final conn = connections.remove(serverId);
    if (conn != null) {
      conn.disposed = true;
      conn.pingTimer?.cancel();
      conn.channel?.sink.close();
      bgLog('disconnected: $serverId');
    }
  });

  service.on('stop').listen((_) {
    for (final conn in connections.values) {
      conn.disposed = true;
      conn.pingTimer?.cancel();
      conn.channel?.sink.close();
    }
    connections.clear();
    service.stopSelf();
    bgLog('stopped');
  });
}

Future<void> _bootConnectAll(
    ServiceInstance service,
    Map<String, _ServerConnection> connections) async {
  try {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_keyServers);
    if (raw == null) {
      bgLog('boot: no servers');
      return;
    }

    final list = jsonDecode(raw) as List;
    bgLog('boot: ${list.length} servers found');

    for (final item in list) {
      try {
        final server        = Map<String, dynamic>.from(item);
        final serverId      = server['id']             as String? ?? '';
        final serverUrl     = server['url']            as String? ?? '';
        final memberId      = server['member_id']      as String? ?? '';
        final rsaPrivateKey = server['rsa_private_key'] as String? ?? '';

        if (serverId.isEmpty || serverUrl.isEmpty ||
            memberId.isEmpty || rsaPrivateKey.isEmpty) {
          bgLog('boot: skipping incomplete server $serverId');
          continue;
        }

        final timestamp = DateTime.now().millisecondsSinceEpoch.toString();
        final signature = _signRsa(memberId + timestamp, rsaPrivateKey);
        if (signature == null) {
          bgLog('boot: signing failed for $serverId');
          continue;
        }

        final authToken = jsonEncode({
          'member_id': memberId,
          'signature': signature,
          'timestamp': timestamp,
        });

        final conn = _ServerConnection(
          serverId: serverId,
          serverUrl: serverUrl,
          memberId: memberId,
          authToken: authToken,
        );
        connections[serverId] = conn;
        // isPaused starts false — connect immediately on boot
        _connectServer(service, conn, connections, isPaused: () => false);
        bgLog('boot: connecting $serverId');
      } catch (e) {
        bgLog('boot: error: $e');
      }
    }
  } catch (e) {
    bgLog('boot load error: $e');
  }
}

String? _signRsa(String data, String privateKeyStr) {
  try {
    final asn1Parser = ASN1Parser(base64.decode(privateKeyStr));
    final seq        = asn1Parser.nextObject() as ASN1Sequence;
    final privateKey = RSAPrivateKey(
      (seq.elements![1] as ASN1Integer).integer!,
      (seq.elements![3] as ASN1Integer).integer!,
      (seq.elements![4] as ASN1Integer).integer!,
      (seq.elements![5] as ASN1Integer).integer!,
    );
    final signer = RSASigner(SHA256Digest(), '0609608648016503040201');
    signer.init(true, PrivateKeyParameter<RSAPrivateKey>(privateKey));
    final sig = signer.generateSignature(
        Uint8List.fromList(utf8.encode(data))) as RSASignature;
    return base64.encode(sig.bytes);
  } catch (e) {
    bgLog('RSA sign error: $e');
    return null;
  }
}

void _connectServer(
  ServiceInstance service,
  _ServerConnection conn,
  Map<String, _ServerConnection> connections, {
  required bool Function() isPaused,
}) {
  if (conn.disposed) return;
  if (isPaused()) {
    bgLog('skipping connect for ${conn.serverId} — paused');
    return;
  }

  try {
    final wsUrl = conn.serverUrl
        .replaceFirst('https://', 'wss://')
        .replaceFirst('http://', 'ws://');

    final ws = WebSocketChannel.connect(Uri.parse(wsUrl));
    conn.channel = ws;

    ws.sink.add(jsonEncode({
      'type': 'AUTH',
      'payload': jsonDecode(conn.authToken),
    }));

    ws.stream.listen(
      (raw) async {
        if (conn.disposed || isPaused()) return;
        try {
          final data    = jsonDecode(raw as String) as Map<String, dynamic>;
          final type    = data['type']    as String;
          final payload = data['payload'] as Map<String, dynamic>? ?? {};

          if (type == 'MESSAGE') {
            final channelId = payload['channel_id'] as String? ?? '';
            await queuePayload(conn.serverId, channelId, payload);
            bgLog('queued message: ${conn.serverId}:$channelId');

            final msgId = payload['message_id'] as String?;
            if (msgId != null) {
              ws.sink.add(jsonEncode({
                'type': 'ACK',
                'payload': {'message_id': msgId},
              }));
            }

            service.invoke('newMessage', {
              'server_id': conn.serverId,
              'channel_id': channelId,
            });

          } else if (type == 'JOIN_REQUEST') {
            bgLog('JOIN_REQUEST received for server ${conn.serverId}');
            await _persistJoinRequest(conn.serverId, payload);
            service.invoke('joinRequest', {
              'server_id': conn.serverId,
              'payload': payload,
            });

          } else if (type == 'JOIN_REQUEST_RESOLVED') {
            final requestId = payload['request_id'] as String?;
            if (requestId != null) {
              await _removePersistedJoinRequest(conn.serverId, requestId);
              bgLog('JOIN_REQUEST_RESOLVED: cleaned $requestId');
            }

          } else if (type == 'AUTH_FAILED') {
            bgLog('AUTH_FAILED: ${conn.serverId}');
            service.invoke('authFailed', {'server_id': conn.serverId});
          }
        } catch (e) {
          bgLog('parse error: $e');
        }
      },
      onError: (_) {
        if (!isPaused()) {
          _scheduleReconnect(service, conn, connections, isPaused: isPaused);
        }
      },
      onDone: () {
        if (!isPaused()) {
          _scheduleReconnect(service, conn, connections, isPaused: isPaused);
        }
      },
    );

    conn.pingTimer?.cancel();
    conn.pingTimer = Timer.periodic(const Duration(minutes: 10), (_) {
      if (!conn.disposed && !isPaused()) {
        try { ws.sink.add(jsonEncode({'type': 'PING'})); } catch (_) {}
      }
    });

    bgLog('connected: ${conn.serverId}');
  } catch (e) {
    bgLog('connect error ${conn.serverId}: $e');
    if (!isPaused()) {
      _scheduleReconnect(service, conn, connections, isPaused: isPaused);
    }
  }
}

void _scheduleReconnect(
  ServiceInstance service,
  _ServerConnection conn,
  Map<String, _ServerConnection> connections, {
  required bool Function() isPaused,
}) {
  if (conn.disposed) return;
  Timer(const Duration(seconds: 5), () {
    if (!conn.disposed &&
        !isPaused() &&
        connections.containsKey(conn.serverId)) {
      bgLog('reconnecting: ${conn.serverId}');
      _connectServer(service, conn, connections, isPaused: isPaused);
    }
  });
}

// ── JOIN_REQUEST persistence ──

Future<void> _persistJoinRequest(
    String serverId, Map<String, dynamic> payload) async {
  try {
    final prefs     = await SharedPreferences.getInstance();
    final raw       = prefs.getString(kIncomingJoinRequests);
    final map       = raw != null
        ? Map<String, dynamic>.from(jsonDecode(raw))
        : <String, dynamic>{};
    final list      = (map[serverId] as List<dynamic>? ?? [])
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
    final requestId = payload['request_id'] as String?;
    if (requestId != null &&
        list.any((r) => r['request_id'] == requestId)) {
      bgLog('JOIN_REQUEST duplicate, skipping: $requestId');
      return;
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    list.removeWhere((r) {
      final expiresAt = r['expires_at'] as int? ?? 0;
      return expiresAt > 0 && expiresAt < now;
    });
    list.add(payload);
    map[serverId] = list;
    await prefs.setString(kIncomingJoinRequests, jsonEncode(map));
    bgLog('persisted join request $requestId for $serverId');
  } catch (e) {
    bgLog('persistJoinRequest error: $e');
  }
}

Future<void> _removePersistedJoinRequest(
    String serverId, String requestId) async {
  try {
    final prefs = await SharedPreferences.getInstance();
    final raw   = prefs.getString(kIncomingJoinRequests);
    if (raw == null) return;
    final map  = Map<String, dynamic>.from(jsonDecode(raw));
    final list = (map[serverId] as List<dynamic>? ?? [])
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
    list.removeWhere((r) => r['request_id'] == requestId);
    map[serverId] = list;
    await prefs.setString(kIncomingJoinRequests, jsonEncode(map));
  } catch (e) {
    bgLog('removePersistedJoinRequest error: $e');
  }
}

// ── Message queue ──

Future<void> queuePayload(
    String serverId, String channelId, Map<String, dynamic> payload) async {
  final prefs = await SharedPreferences.getInstance();
  final raw   = prefs.getString(kQueuedPayloads);
  final map   = raw != null
      ? Map<String, dynamic>.from(jsonDecode(raw))
      : <String, dynamic>{};
  final key  = '$serverId:$channelId';
  final list = (map[key] as List<dynamic>? ?? [])
      .map((e) => Map<String, dynamic>.from(e))
      .toList();
  list.add(payload);
  map[key] = list;
  await prefs.setString(kQueuedPayloads, jsonEncode(map));
}

Future<void> clearAllQueues() async {
  final prefs = await SharedPreferences.getInstance();
  await prefs.remove(kQueuedPayloads);
}

void bgLog(String msg) {
  // ignore: avoid_print
  print('[BG] $msg');
}