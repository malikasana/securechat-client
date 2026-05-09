import 'dart:async';
import 'dart:convert';
import 'package:web_socket_channel/web_socket_channel.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../crypto/rsa_handler.dart';

// Same key used by StorageService and background_message_service
const String _kIncomingJoinRequests = 'incoming_join_requests';

class WebSocketService {
  static WebSocketService? _instance;
  static WebSocketService get instance =>
      _instance ??= WebSocketService._();
  WebSocketService._();

  WebSocketChannel? _channel;
  Timer? _pingTimer;
  Timer? _reconnectTimer;
  bool _isConnected = false;
  bool _isConnecting = false;

  String? _serverUrl;
  String? _memberId;
  String? _privateKey;
  String? _serverId; // tracked so we know where to persist join requests

  // Persistent raw payload queue — survives HomeScreen disposal.
  final Map<String, List<Map<String, dynamic>>> _pendingPayloads = {};

  bool _homeScreenActive = false;

  void setHomeScreenActive(bool active) {
    _homeScreenActive = active;
  }

  Function(Map<String, dynamic>)? onMessage;
  Function(Map<String, dynamic>)? onJoinRequest;
  Function(Map<String, dynamic>)? onMemberJoined;
  Function(String)? onMemberLeft;
  Function(String)? onDelivered;
  Function(String)? onUndelivered;
  Function(bool)? onRequestsLockChanged;
  Function()? onAuthFailed;
  Function()? onConnected;
  Function()? onDisconnected;
  Function(Map<String, dynamic>)? onKeyDistribution;

  bool get isConnected => _isConnected;

  List<Map<String, dynamic>> drainPendingPayloads(String channelId) {
    final payloads = List<Map<String, dynamic>>.from(
        _pendingPayloads[channelId] ?? []);
    _pendingPayloads.remove(channelId);
    return payloads;
  }

  List<String> get pendingChannelIds => _pendingPayloads.keys.toList();

  Future<void> connect({
    required String serverUrl,
    required String memberId,
    required String privateKey,
    String? serverId,
  }) async {
    if (_isConnecting || _isConnected) return;

    _serverUrl = serverUrl;
    _memberId  = memberId;
    _privateKey = privateKey;
    _serverId  = serverId;
    _isConnecting = true;

    try {
      final wsUrl = serverUrl
          .replaceFirst('https://', 'wss://')
          .replaceFirst('http://', 'ws://');

      _channel = WebSocketChannel.connect(Uri.parse(wsUrl));

      final timestamp = DateTime.now().millisecondsSinceEpoch.toString();
      final signature = RsaHandler.sign(memberId + timestamp, privateKey);

      _send({
        'type': 'AUTH',
        'payload': {
          'member_id': memberId,
          'signature': signature,
          'timestamp': timestamp,
        },
      });

      _channel!.stream.listen(
        _onData,
        onError: _onError,
        onDone: _onDone,
      );

      _isConnected = true;
      _isConnecting = false;
      _startPing();
      onConnected?.call();
    } catch (e) {
      _isConnecting = false;
      _scheduleReconnect();
    }
  }

  void disconnect() {
    _pingTimer?.cancel();
    _reconnectTimer?.cancel();
    _channel?.sink.close();
    _channel = null;
    _isConnected = false;
    _isConnecting = false;
    _serverUrl = null;
    _memberId  = null;
    _privateKey = null;
    _serverId  = null;
    // _pendingPayloads intentionally NOT cleared
  }

  void sendMessage({
    required String channelId,
    required String encryptedBlob,
    required String senderId,
    required String messageId,
    String senderCurve25519PublicKeyHex = '',
  }) {
    if (!_isConnected) return;
    _send({
      'type': 'MESSAGE',
      'payload': {
        'channel_id': channelId,
        'encrypted_blob': encryptedBlob,
        'sender_id': senderId,
        'message_id': messageId,
        'sender_curve25519_public_key': senderCurve25519PublicKeyHex,
      },
    });
  }

  void sendGroupMessage({
    required String channelId,
    required String senderId,
    required String messageId,
    required String senderCurve25519PublicKeyHex,
    required List<Map<String, String>> recipients,
  }) {
    if (!_isConnected) return;
    _send({
      'type': 'MESSAGE',
      'payload': {
        'channel_id': channelId,
        'sender_id': senderId,
        'message_id': messageId,
        'sender_curve25519_public_key': senderCurve25519PublicKeyHex,
        'recipients': recipients,
      },
    });
  }

  void sendJoinResponse({
    required String requestId,
    required bool approved,
  }) {
    if (!_isConnected || _memberId == null || _privateKey == null) return;

    final timestamp = DateTime.now().millisecondsSinceEpoch.toString();
    final signature = RsaHandler.sign(_memberId! + timestamp, _privateKey!);

    _send({
      'type': 'JOIN_RESPONSE',
      'payload': {
        'request_id': requestId,
        'approved': approved,
        'member_id': _memberId,
        'signature': signature,
        'timestamp': timestamp,
      },
    });
  }

  void sendAck(String messageId) {
    if (!_isConnected) return;
    _send({
      'type': 'ACK',
      'payload': {'message_id': messageId},
    });
  }

  void sendKeyDistribution({
    required String toMemberId,
    required String fromMemberId,
    required String channelId,
    required String encryptedKeyBlob,
  }) {
    if (!_isConnected) return;
    _send({
      'type': 'KEY_DISTRIBUTION',
      'payload': {
        'to_member_id': toMemberId,
        'from_member_id': fromMemberId,
        'channel_id': channelId,
        'encrypted_key_blob': encryptedKeyBlob,
      },
    });
  }

  void _send(Map<String, dynamic> data) {
    try {
      _channel?.sink.add(jsonEncode(data));
    } catch (_) {}
  }

  void _onData(dynamic raw) {
    try {
      final data    = jsonDecode(raw as String) as Map<String, dynamic>;
      final type    = data['type']    as String;
      final payload = data['payload'] as Map<String, dynamic>? ?? {};

      switch (type) {
        case 'AUTH_FAILED':
          _isConnected = false;
          onAuthFailed?.call();
          break;

        case 'MESSAGE':
          final channelId = payload['channel_id'] as String? ?? '';
          if (_homeScreenActive && onMessage != null) {
            onMessage!.call(payload);
          } else {
            _pendingPayloads[channelId] ??= [];
            _pendingPayloads[channelId]!.add(payload);
          }
          final msgId = payload['message_id'] as String?;
          if (msgId != null) sendAck(msgId);
          break;

        case 'JOIN_REQUEST':
          if (_homeScreenActive && onJoinRequest != null) {
            // HomeScreen is open — deliver live
            onJoinRequest!.call(payload);
          } else {
            // App is on another screen (ServersScreen etc.) or in background.
            // The background service isolate already handles this when it's
            // running. But if only the foreground WS service received it
            // (e.g. app was foregrounded via WebSocketService but HomeScreen
            // not mounted), we persist it here as a safety net.
            _persistJoinRequestFallback(payload);
          }
          break;

        case 'JOIN_REQUEST_RESOLVED':
          // Clean up persisted request so badge goes away
          final requestId = payload['request_id'] as String?;
          if (requestId != null && _serverId != null) {
            _removePersistedJoinRequest(_serverId!, requestId);
          }
          break;

        case 'MEMBER_JOINED':
          onMemberJoined?.call(payload);
          break;

        case 'MEMBER_LEFT':
          final memberId = payload['member_id'] as String?;
          if (memberId != null) onMemberLeft?.call(memberId);
          break;

        case 'DELIVERED':
          final msgId = payload['message_id'] as String?;
          if (msgId != null) onDelivered?.call(msgId);
          break;

        case 'UNDELIVERED':
          final msgId = payload['message_id'] as String?;
          if (msgId != null) onUndelivered?.call(msgId);
          break;

        case 'REQUESTS_LOCK_CHANGED':
          final locked = payload['locked'] as bool?;
          if (locked != null) onRequestsLockChanged?.call(locked);
          break;

        case 'KEY_DISTRIBUTION':
          onKeyDistribution?.call(payload);
          break;

        case 'PONG':
          break;
      }
    } catch (_) {}
  }

  // Fallback: persist a JOIN_REQUEST that arrived on the foreground WS
  // connection when HomeScreen was not active, using the same SharedPreferences
  // key as StorageService and background_message_service so everything reads
  // from one place.
  Future<void> _persistJoinRequestFallback(
      Map<String, dynamic> payload) async {
    if (_serverId == null) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw   = prefs.getString(_kIncomingJoinRequests);
      final map   = raw != null
          ? Map<String, dynamic>.from(jsonDecode(raw))
          : <String, dynamic>{};

      final list = (map[_serverId!] as List<dynamic>? ?? [])
          .map((e) => Map<String, dynamic>.from(e))
          .toList();

      final requestId = payload['request_id'] as String?;
      if (requestId != null &&
          list.any((r) => r['request_id'] == requestId)) {
        return; // already persisted by background isolate
      }

      // Prune expired requests
      final now = DateTime.now().millisecondsSinceEpoch;
      list.removeWhere((r) {
        final expiresAt = r['expires_at'] as int? ?? 0;
        return expiresAt > 0 && expiresAt < now;
      });

      list.add(payload);
      map[_serverId!] = list;
      await prefs.setString(_kIncomingJoinRequests, jsonEncode(map));
    } catch (_) {}
  }

  Future<void> _removePersistedJoinRequest(
      String serverId, String requestId) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw   = prefs.getString(_kIncomingJoinRequests);
      if (raw == null) return;
      final map  = Map<String, dynamic>.from(jsonDecode(raw));
      final list = (map[serverId] as List<dynamic>? ?? [])
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
      list.removeWhere((r) => r['request_id'] == requestId);
      map[serverId] = list;
      await prefs.setString(_kIncomingJoinRequests, jsonEncode(map));
    } catch (_) {}
  }

  void _onError(dynamic error) {
    _isConnected = false;
    onDisconnected?.call();
    _scheduleReconnect();
  }

  void _onDone() {
    _isConnected = false;
    onDisconnected?.call();
    _scheduleReconnect();
  }

  void _startPing() {
    _pingTimer?.cancel();
    _pingTimer = Timer.periodic(const Duration(minutes: 10), (_) {
      if (_isConnected) _send({'type': 'PING'});
    });
  }

  void _scheduleReconnect() {
    _reconnectTimer?.cancel();
    _reconnectTimer = Timer(const Duration(seconds: 5), () {
      if (!_isConnected &&
          _serverUrl  != null &&
          _memberId   != null &&
          _privateKey != null) {
        connect(
          serverUrl: _serverUrl!,
          memberId: _memberId!,
          privateKey: _privateKey!,
          serverId: _serverId,
        );
      }
    });
  }
}