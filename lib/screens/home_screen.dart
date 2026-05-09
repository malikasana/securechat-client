import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:cryptography/cryptography.dart';
import 'package:vibration/vibration.dart';
import 'dart:convert';
import '../models/server.dart';
import '../models/message.dart';
import '../services/websocket_service.dart';
import '../services/storage_service.dart';
import '../crypto/rsa_handler.dart';
import '../crypto/e2ee_handler.dart';
import '../crypto/double_ratchet.dart';
import '../crypto/sender_key_ratchet.dart';
import '../services/ratchet_storage.dart';
import 'chat_screen.dart';
import 'approval_screen.dart';
import 'settings_screen.dart';
import '../services/background_service_manager.dart';

class HomeScreen extends StatefulWidget {
  final Server server;
  final VoidCallback onToggleTheme;

  const HomeScreen({
    super.key,
    required this.server,
    required this.onToggleTheme,
  });

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  List<Map<String, dynamic>> _members         = [];
  List<Map<String, dynamic>> _pendingRequests = [];
  List<Map<String, dynamic>> _channels        = [];
  bool _wsConnected = false;
  final E2EEHandler _e2ee = E2EEHandler();
  SimpleKeyPair? _myKeyPair;
  final Map<String, int> _unread = {};
  String? _openChannelId;

  final Map<String, List<Message>> _messageBuffer = {};
  final Map<String, SenderKeyState> _mySenderKeys = {};

  Function(Message)? _liveChatCallback;
  String? _liveChatChannelId;
  bool _isOpeningChat = false;

  late Server _server;

  @override
  void initState() {
    super.initState();
    debugPrint('[HOME] initState: server=${widget.server.name}');
    _server = widget.server;
    _channels = [
      {
        'id': 'general',
        'name': 'general',
        'type': 'group',
        'online': true,
        'member_count': 1,
      },
    ];
    _init();
  }

  @override
  void dispose() {
    debugPrint('[HOME] dispose');
    WebSocketService.instance.setHomeScreenActive(false);
    BackgroundServiceManager.instance.clearNewMessageCallback(_server.id);
    BackgroundServiceManager.instance.onJoinRequest = null;
    // Tell bg service to reconnect — app going to background
    BackgroundServiceManager.instance.appBackgrounded();
    super.dispose();
  }

  Future<void> _init() async {
    debugPrint('[HOME] init started');
    final fresh = await StorageService.getServerById(widget.server.id);
    if (fresh != null) {
      _server = fresh;
    }
    await _setupE2EE();
    _setupWebSocketCallbacks();

    if (!WebSocketService.instance.isConnected) {
      await _connectWebSocket();
    } else {
      if (mounted) setState(() => _wsConnected = true);
    }
    WebSocketService.instance.setHomeScreenActive(true);

    // Pause bg service WS + drain anything queued while app was closed.
    // This is the ONLY place messages come from on open — no double connection.
    final bgPayloads = await BackgroundServiceManager.instance
        .appForegrounded(_server.id);
    debugPrint('[HOME] drained ${bgPayloads.length} bg payloads on open');
    await _processBgPayloads(bgPayloads);

    // Set up callbacks AFTER drain so live messages start flowing
    BackgroundServiceManager.instance.setNewMessageCallback(
      _server.id,
      (channelId) {
        // bg service should be paused while we're open, so this fires only
        // if something slipped through — drain it safely
        debugPrint('[HOME] unexpected bg newMessage notify — draining');
        BackgroundServiceManager.instance
            .drainServerQueue(_server.id)
            .then(_processBgPayloads);
      },
    );

    BackgroundServiceManager.instance.onJoinRequest = (serverId, payload) {
      if (serverId != _server.id) return;
      _loadPersistedRequests();
    };

    await _loadPersistedRequests();
    await _fetchData();
    await _drainWebSocketQueue();
    await _initMySenderKeys();
    debugPrint('[HOME] init complete');
  }

  // Process payloads that were queued by the background service
  Future<void> _processBgPayloads(
      List<Map<String, dynamic>> payloads) async {
    for (final payload in payloads) {
      final channelId     = payload['channel_id']    as String? ?? '';
      final encryptedBlob = payload['encrypted_blob'] as String? ?? '';
      String content      = encryptedBlob;

      final senderKeyHex =
          payload['sender_curve25519_public_key'] as String? ?? '';
      final looksLikeHex = encryptedBlob.length >= 80 &&
          RegExp(r'^[0-9a-fA-F]+$').hasMatch(encryptedBlob);

      if (_myKeyPair != null && senderKeyHex.isNotEmpty && looksLikeHex) {
        try {
          final senderPubKeyBytes = List<int>.generate(
            senderKeyHex.length ~/ 2,
            (i) => int.parse(
                senderKeyHex.substring(i * 2, i * 2 + 2), radix: 16),
          );
          final senderPublicKey = SimplePublicKey(
            senderPubKeyBytes,
            type: KeyPairType.x25519,
          );
          content = await _e2ee.decrypt(
              encryptedBlob, _myKeyPair!, senderPublicKey);
          debugPrint('[HOME] bg payload decrypted for $channelId');
        } catch (e) {
          debugPrint('[HOME] bg decrypt failed: $e');
        }
      }

      final msg = Message(
        id: payload['message_id'] ??
            DateTime.now().millisecondsSinceEpoch.toString(),
        senderId: payload['sender_id'] ?? '',
        senderName: payload['sender_name'] ?? '',
        content: content,
        timestamp: DateTime.now(),
        isMe: false,
      );

      _messageBuffer[channelId] ??= [];
      _messageBuffer[channelId]!.add(msg);

      if (mounted) {
        setState(() {
          _unread[channelId] = (_messageBuffer[channelId]?.length ?? 0);
        });
      }
    }
  }

  Future<void> _handleIncomingJoinRequest(
      Map<String, dynamic> payload) async {
    await StorageService.addIncomingRequest(
      serverId: _server.id,
      payload: payload,
    );
    if (mounted) {
      setState(() {
        final exists = _pendingRequests
            .any((r) => r['request_id'] == payload['request_id']);
        if (!exists) _pendingRequests.add(payload);
      });
    }
  }

  Future<void> _loadPersistedRequests() async {
    final now   = DateTime.now().millisecondsSinceEpoch;
    final saved = await StorageService.getIncomingRequests(_server.id);

    for (final req in saved) {
      final expiresAt = req['expires_at'] as int? ?? 0;
      if (expiresAt > 0 && expiresAt < now) {
        await StorageService.removeIncomingRequest(
          serverId: _server.id,
          requestId: req['request_id'] as String,
        );
      }
    }

    final active = saved.where((r) {
      final expiresAt = r['expires_at'] as int? ?? 0;
      return expiresAt == 0 || expiresAt > now;
    }).toList();

    debugPrint('[HOME] loaded ${active.length} active persisted requests');

    if (mounted && active.isNotEmpty) {
      setState(() {
        for (final req in active) {
          final exists = _pendingRequests
              .any((r) => r['request_id'] == req['request_id']);
          if (!exists) _pendingRequests.add(req);
        }
      });
    }
  }

  Future<void> _setupE2EE() async {
    debugPrint('[E2EE] setting up keypair');
    try {
      if (_server.curve25519PrivateKey.isEmpty) {
        _myKeyPair = await _e2ee.generateKeyPair();
        final pubKey    = await _e2ee.getPublicKey(_myKeyPair!);
        final pubKeyHex = pubKey.bytes
            .map((b) => b.toRadixString(16).padLeft(2, '0'))
            .join();
        final updated = Server(
          id: _server.id,
          url: _server.url,
          name: _server.name,
          memberId: _server.memberId,
          displayName: _server.displayName,
          rsaPrivateKey: _server.rsaPrivateKey,
          rsaPublicKey: _server.rsaPublicKey,
          curve25519PrivateKey: base64.encode(
              await _myKeyPair!.extractPrivateKeyBytes()),
          curve25519PublicKey: pubKeyHex,
          isFounder: _server.isFounder,
          joinedAt: _server.joinedAt,
        );
        await StorageService.updateServer(updated);
        _server = updated;
        debugPrint('[E2EE] new keypair saved');
      } else {
        final privBytes = base64.decode(_server.curve25519PrivateKey);
        _myKeyPair = await X25519().newKeyPairFromSeed(privBytes);
        debugPrint('[E2EE] keypair restored');
      }
    } catch (e) {
      debugPrint('[E2EE] error: $e');
    }
  }

  void _setupWebSocketCallbacks() {
    final ws = WebSocketService.instance;

    ws.onConnected = () {
      if (mounted) setState(() => _wsConnected = true);
    };

    ws.onDisconnected = () {
      if (mounted) setState(() => _wsConnected = false);
    };

    ws.onJoinRequest = (payload) async {
      debugPrint('[WS] JOIN_REQUEST from: ${payload['requester_name']}');
      await _handleIncomingJoinRequest(payload);
    };

    ws.onMemberJoined = (payload) {
      debugPrint('[WS] MEMBER_JOINED: ${payload['display_name']}');
      if (mounted) {
        setState(() {
          final normalizedMember = {
            ...payload,
            'id': payload['member_id'] ?? payload['id'] ?? '',
          };
          _members.add(normalizedMember);
          final newChannelId = _dmChannelId(
              _server.memberId,
              payload['member_id'] ?? payload['id'] ?? '');
          final exists = _channels.any((c) => c['id'] == newChannelId);
          if (!exists) {
            _channels.add({
              'id': newChannelId,
              'name': payload['display_name'],
              'type': 'dm',
              'online': true,
              'curve25519_public_key':
                  payload['curve25519_public_key'] ?? '',
            });
          }
          final generalIdx =
              _channels.indexWhere((c) => c['type'] == 'group');
          if (generalIdx != -1) {
            _channels[generalIdx] = {
              ..._channels[generalIdx],
              'member_count': _members.length,
            };
          }
        });
      }
      _distributeSenderKeysToMember(payload);
    };

    ws.onMemberLeft = (memberId) {
      if (mounted) {
        setState(() {
          _members.removeWhere((m) => m['id'] == memberId);
          _channels.removeWhere(
              (c) => c['type'] == 'dm' && c['id'].contains(memberId));
          final generalIdx =
              _channels.indexWhere((c) => c['type'] == 'group');
          if (generalIdx != -1) {
            _channels[generalIdx] = {
              ..._channels[generalIdx],
              'member_count': _members.length,
            };
          }
        });
      }
    };

    ws.onAuthFailed = () {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Authentication failed.')),
        );
      }
    };

    ws.onKeyDistribution = (payload) async {
      await _processKeyDistribution(payload);
    };

    ws.onMessage = (payload) async {
      final channelId     = payload['channel_id'] as String? ?? '';
      final encryptedBlob = payload['encrypted_blob'] as String? ?? '';
      String content      = encryptedBlob;

      final senderKeyHex =
          payload['sender_curve25519_public_key'] as String? ?? '';
      final looksLikeHex = encryptedBlob.length >= 80 &&
          RegExp(r'^[0-9a-fA-F]+$').hasMatch(encryptedBlob);

      if (_myKeyPair != null && senderKeyHex.isNotEmpty && looksLikeHex) {
        try {
          final senderPubKeyBytes = List<int>.generate(
            senderKeyHex.length ~/ 2,
            (i) => int.parse(
                senderKeyHex.substring(i * 2, i * 2 + 2), radix: 16),
          );
          final senderPublicKey = SimplePublicKey(
            senderPubKeyBytes,
            type: KeyPairType.x25519,
          );
          content = await _e2ee.decrypt(
              encryptedBlob, _myKeyPair!, senderPublicKey);
        } catch (e) {
          debugPrint('[WS] decrypt failed: $e');
        }
      }

      final msg = Message(
        id: payload['message_id'] ??
            DateTime.now().millisecondsSinceEpoch.toString(),
        senderId: payload['sender_id'] ?? '',
        senderName: payload['sender_name'] ?? '',
        content: content,
        timestamp: DateTime.now(),
        isMe: false,
      );

      _messageBuffer[channelId] ??= [];
      _messageBuffer[channelId]!.add(msg);

      if (channelId == _liveChatChannelId && _liveChatCallback != null) {
        _liveChatCallback!(msg);
        _messageBuffer[channelId]?.remove(msg);
        if (_messageBuffer[channelId]?.isEmpty ?? false) {
          _messageBuffer.remove(channelId);
        }
      } else {
        if (mounted) {
          setState(() {
            _unread[channelId] = (_unread[channelId] ?? 0) + 1;
          });
          Vibration.hasVibrator().then((has) {
            if (has == true) Vibration.vibrate(duration: 80);
          });
        }
      }
    };
  }

  Future<void> _distributeSenderKeysToMember(
      Map<String, dynamic> memberPayload) async {
    if (_myKeyPair == null) return;
    final newMemberId = memberPayload['member_id'] as String? ??
        memberPayload['id'] as String? ?? '';
    final newMemberKeyHex =
        memberPayload['curve25519_public_key'] as String? ?? '';
    if (newMemberId.isEmpty || newMemberKeyHex.isEmpty) return;

    try {
      final recipientPubKeyBytes = List<int>.generate(
        newMemberKeyHex.length ~/ 2,
        (i) => int.parse(
            newMemberKeyHex.substring(i * 2, i * 2 + 2), radix: 16),
      );
      final recipientPublicKey = SimplePublicKey(
        recipientPubKeyBytes,
        type: KeyPairType.x25519,
      );

      for (final channel in _channels) {
        if (channel['type'] != 'group') continue;
        final channelId = channel['id'] as String;

        var senderKey = _mySenderKeys[channelId];
        senderKey ??= await SenderKeyRatchet.generateSenderKey(
          memberId: _server.memberId,
          channelId: channelId,
        );
        _mySenderKeys[channelId] = senderKey;
        await SenderKeyStorage.save(_server.id, channelId, senderKey);

        final encryptedBlob = await SenderKeyRatchet.createDistribution(
          state: senderKey,
          ourKeyPair: _myKeyPair!,
          recipientPublicKey: recipientPublicKey,
        );

        WebSocketService.instance.sendKeyDistribution(
          toMemberId: newMemberId,
          fromMemberId: _server.memberId,
          channelId: channelId,
          encryptedKeyBlob: encryptedBlob,
        );
      }
    } catch (e) {
      debugPrint('[HOME] sender key distribution error: $e');
    }
  }

  Future<void> _processKeyDistribution(
      Map<String, dynamic> payload) async {
    if (_myKeyPair == null) return;
    final fromMemberId  = payload['from_member_id']     as String? ?? '';
    final channelId     = payload['channel_id']         as String? ?? '';
    final encryptedBlob = payload['encrypted_key_blob'] as String? ?? '';
    if (fromMemberId.isEmpty || encryptedBlob.isEmpty) return;

    try {
      final sender = _members.firstWhere(
        (m) => m['id'] == fromMemberId || m['member_id'] == fromMemberId,
        orElse: () => {},
      );
      if (sender.isEmpty) return;

      final senderKeyHex = sender['curve25519_public_key'] as String? ?? '';
      if (senderKeyHex.isEmpty) return;

      final senderPubKeyBytes = List<int>.generate(
        senderKeyHex.length ~/ 2,
        (i) => int.parse(
            senderKeyHex.substring(i * 2, i * 2 + 2), radix: 16),
      );
      final senderPublicKey = SimplePublicKey(
        senderPubKeyBytes,
        type: KeyPairType.x25519,
      );

      final senderKeyState = await SenderKeyRatchet.processDistribution(
        encryptedBlob: encryptedBlob,
        ourKeyPair: _myKeyPair!,
        senderPublicKey: senderPublicKey,
      );

      await SenderKeyStorage.save(_server.id, channelId, senderKeyState);
    } catch (e) {
      debugPrint('[HOME] process key distribution error: $e');
    }
  }

  Future<void> _connectWebSocket() async {
    await WebSocketService.instance.connect(
      serverUrl: _server.url,
      memberId: _server.memberId,
      privateKey: _server.rsaPrivateKey,
      serverId: _server.id,
    );
  }

  Future<void> _initMySenderKeys() async {
    if (_myKeyPair == null) return;
    for (final channel in _channels) {
      if (channel['type'] != 'group') continue;
      final channelId = channel['id'] as String;
      var existing = await SenderKeyStorage.load(
          _server.id, channelId, _server.memberId);
      existing ??= await SenderKeyRatchet.generateSenderKey(
        memberId: _server.memberId,
        channelId: channelId,
      );
      _mySenderKeys[channelId] = existing;
      await SenderKeyStorage.save(_server.id, channelId, existing);
    }
  }

  Future<void> _drainWebSocketQueue() async {
    final ws         = WebSocketService.instance;
    final channelIds = List<String>.from(ws.pendingChannelIds);

    for (final channelId in channelIds) {
      final payloads = ws.drainPendingPayloads(channelId);

      for (final payload in payloads) {
        final encryptedBlob =
            payload['encrypted_blob'] as String? ?? '';
        String content = encryptedBlob;

        final senderKeyHex =
            payload['sender_curve25519_public_key'] as String? ?? '';
        final looksLikeHex = encryptedBlob.length >= 80 &&
            RegExp(r'^[0-9a-fA-F]+$').hasMatch(encryptedBlob);

        if (_myKeyPair != null &&
            senderKeyHex.isNotEmpty &&
            looksLikeHex) {
          try {
            final senderPubKeyBytes = List<int>.generate(
              senderKeyHex.length ~/ 2,
              (i) => int.parse(
                  senderKeyHex.substring(i * 2, i * 2 + 2), radix: 16),
            );
            final senderPublicKey = SimplePublicKey(
              senderPubKeyBytes,
              type: KeyPairType.x25519,
            );
            content = await _e2ee.decrypt(
                encryptedBlob, _myKeyPair!, senderPublicKey);
          } catch (e) {
            debugPrint('[HOME] drain decrypt failed: $e');
          }
        }

        final msg = Message(
          id: payload['message_id'] ??
              DateTime.now().millisecondsSinceEpoch.toString(),
          senderId: payload['sender_id'] ?? '',
          senderName: payload['sender_name'] ?? '',
          content: content,
          timestamp: DateTime.now(),
          isMe: false,
        );

        _messageBuffer[channelId] ??= [];
        _messageBuffer[channelId]!.add(msg);
      }

      if (mounted &&
          (_messageBuffer[channelId]?.isNotEmpty ?? false)) {
        setState(() {
          _unread[channelId] = (_messageBuffer[channelId]?.length ?? 0);
        });
      }
    }
  }

  Future<void> _fetchData() async {
    try {
      final headers = RsaHandler.buildAuthHeaders(
        _server.memberId,
        _server.rsaPrivateKey,
      );

      final membersRes = await http.get(
        Uri.parse('${_server.url}/api/members'),
        headers: headers,
      ).timeout(const Duration(seconds: 10));

      final channelsRes = await http.get(
        Uri.parse('${_server.url}/api/channels'),
        headers: headers,
      ).timeout(const Duration(seconds: 10));

      if (!mounted) return;

      List<Map<String, dynamic>> fetchedMembers = [];
      if (membersRes.statusCode == 200) {
        final body    = jsonDecode(membersRes.body) as Map<String, dynamic>;
        final members = body['members'] as List;
        fetchedMembers =
            members.map((m) => m as Map<String, dynamic>).toList();
        setState(() => _members = fetchedMembers);
      }

      if (channelsRes.statusCode == 200) {
        final data     = jsonDecode(channelsRes.body);
        final channels = data['channels'] as List? ?? [];
        final List<Map<String, dynamic>> built = [];

        for (final ch in channels) {
          final type      = ch['type'] as String;
          final memberIds = (ch['member_ids'] is String
              ? jsonDecode(ch['member_ids'])
              : ch['member_ids']) as List;

          if (type == 'general') {
            built.add({
              'id': ch['id'],
              'name': 'general',
              'type': 'group',
              'online': true,
              'member_count': fetchedMembers.length,
            });
          } else if (type == 'dm') {
            final otherId = memberIds.firstWhere(
              (id) => id != _server.memberId,
              orElse: () => null,
            );
            if (otherId != null) {
              final other = fetchedMembers.firstWhere(
                (m) => m['id'] == otherId,
                orElse: () => {},
              );
              if (other.isNotEmpty) {
                built.add({
                  'id': ch['id'],
                  'name': other['display_name'] ?? 'unknown',
                  'type': 'dm',
                  'online': other['online'] ?? false,
                  'curve25519_public_key':
                      other['curve25519_public_key'] ?? '',
                });
              }
            }
          }
        }

        if (mounted) {
          setState(() {
            for (final fetched in built) {
              final idx =
                  _channels.indexWhere((c) => c['id'] == fetched['id']);
              if (idx != -1) {
                _channels[idx] = fetched;
              } else {
                _channels.add(fetched);
              }
            }
          });
        }
      }
    } catch (e) {
      debugPrint('[FETCH] exception: $e');
    }
  }

  String _dmChannelId(String a, String b) {
    final sorted = [a, b]..sort();
    return '${sorted[0]}:${sorted[1]}';
  }

  void _openApprovals() {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => ApprovalScreen(
          serverId: _server.id,
          requests: List.from(_pendingRequests),
          onApprove: (id) {
            StorageService.removeIncomingRequest(
                serverId: _server.id, requestId: id);
            setState(() => _pendingRequests
                .removeWhere((r) => r['request_id'] == id));
          },
          onReject: (id) {
            StorageService.removeIncomingRequest(
                serverId: _server.id, requestId: id);
            setState(() => _pendingRequests
                .removeWhere((r) => r['request_id'] == id));
          },
        ),
      ),
    );
  }

  void _openServerInfo() {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => SettingsScreen(
          onToggleTheme: widget.onToggleTheme,
          server: _server,
        ),
      ),
    );
  }

  Future<void> _openChat(Map<String, dynamic> channel) async {
    if (_isOpeningChat) return;
    _isOpeningChat = true;
    final channelId = channel['id'] as String;
    final name      = channel['name'] as String;
    final isGroup   = channel['type'] == 'group';

    final buffered =
        List<Message>.from(_messageBuffer[channelId] ?? []);
    _messageBuffer.remove(channelId);

    setState(() {
      _openChannelId     = channelId;
      _unread.remove(channelId);
      _liveChatChannelId = channelId;
    });

    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => ChatScreen(
          chatId: channelId,
          chatName: name,
          isGroup: isGroup,
          myName: _server.displayName,
          senderId: _server.memberId,
          myKeyPair: _myKeyPair,
          recipientCurve25519PublicKeyHex:
              channel['curve25519_public_key'] as String? ?? '',
          members: _members,
          myCurve25519PublicKeyHex: _server.curve25519PublicKey,
          initialMessages: buffered,
          serverId: _server.id,
          mySenderKey: _mySenderKeys[channelId],
          recipientMemberId: channel['type'] == 'dm'
              ? (channel['id'] as String)
                  .replaceAll(_server.memberId, '')
                  .replaceAll(':', '')
              : '',
          onRegisterLiveCallback: (cb) {
            _liveChatCallback = cb;
          },
          onUnregisterLiveCallback: () {
            _liveChatCallback = null;
          },
        ),
      ),
    );

    _isOpeningChat = false;
    _setupWebSocketCallbacks();
    setState(() {
      _openChannelId     = null;
      _liveChatChannelId = null;
      _liveChatCallback  = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).primaryColor;
    final isDark  = Theme.of(context).brightness == Brightness.dark;

    return Scaffold(
      body: Column(
        children: [
          Container(
            padding: const EdgeInsets.fromLTRB(8, 52, 16, 12),
            decoration: BoxDecoration(
              color: Theme.of(context).appBarTheme.backgroundColor,
              border: Border(
                bottom: BorderSide(
                  color: Theme.of(context).dividerColor,
                  width: 0.5,
                ),
              ),
            ),
            child: Row(
              children: [
                IconButton(
                  icon: Icon(Icons.arrow_back_ios,
                    size: 16,
                    color: Theme.of(context).textTheme.bodySmall?.color),
                  onPressed: () => Navigator.pop(context),
                ),
                Container(
                  width: 7, height: 7,
                  decoration: BoxDecoration(
                    color: _wsConnected ? primary : Colors.grey,
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(widget.server.name,
                    style: TextStyle(
                      fontSize: 13,
                      color: primary,
                      letterSpacing: 1.5,
                      fontWeight: FontWeight.w500,
                    ),
                    overflow: TextOverflow.ellipsis),
                ),
                GestureDetector(
                  onTap: _openApprovals,
                  child: Container(
                    margin: const EdgeInsets.only(right: 8),
                    padding: const EdgeInsets.symmetric(
                        horizontal: 8, vertical: 4),
                    decoration: BoxDecoration(
                      color: _pendingRequests.isNotEmpty
                          ? const Color(0xFFf87171).withOpacity(0.12)
                          : primary.withOpacity(0.08),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: _pendingRequests.isNotEmpty
                            ? const Color(0xFFf87171).withOpacity(0.3)
                            : primary.withOpacity(0.2),
                        width: 0.5,
                      ),
                    ),
                    child: Row(
                      children: [
                        Icon(Icons.person_add_outlined,
                          size: 12,
                          color: _pendingRequests.isNotEmpty
                              ? const Color(0xFFf87171)
                              : primary.withOpacity(0.6)),
                        if (_pendingRequests.isNotEmpty) ...[
                          const SizedBox(width: 4),
                          Text('${_pendingRequests.length}',
                            style: const TextStyle(
                              fontSize: 10,
                              color: Color(0xFFf87171),
                              fontWeight: FontWeight.w500,
                            )),
                        ],
                      ],
                    ),
                  ),
                ),
                GestureDetector(
                  onTap: _openServerInfo,
                  child: Icon(Icons.settings_outlined,
                    size: 20,
                    color: Theme.of(context).textTheme.bodySmall?.color),
                ),
              ],
            ),
          ),

          if (!_wsConnected)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(vertical: 6),
              color: Colors.grey.withOpacity(0.1),
              child: Center(
                child: Text('connecting...',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    fontSize: 10,
                    letterSpacing: 1,
                  )),
              ),
            ),

          Expanded(
            child: ListView(
              padding: const EdgeInsets.symmetric(vertical: 8),
              children: [
                _buildSectionLabel('CHATS'),
                ..._channels
                    .map((c) => _buildChannelTile(c, primary, isDark)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSectionLabel(String label) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
      child: Text(label,
        style: Theme.of(context).textTheme.bodySmall?.copyWith(
          fontSize: 9,
          letterSpacing: 1.5,
        )),
    );
  }

  Widget _buildChannelTile(
      Map<String, dynamic> channel, Color primary, bool isDark) {
    final isGroup    = channel['type'] == 'group';
    final isOnline   = channel['online'] as bool? ?? false;
    final name       = channel['name'] as String;
    final channelId  = channel['id'] as String;
    final unreadCount = _unread[channelId] ?? 0;

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () => _openChat(channel),
        splashColor: primary.withOpacity(0.08),
        highlightColor: primary.withOpacity(0.04),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          decoration: BoxDecoration(
            border: Border(
              bottom: BorderSide(
                color: Theme.of(context).dividerColor,
                width: 0.5,
              ),
            ),
          ),
          child: Row(
            children: [
              Container(
                width: 42, height: 42,
                decoration: BoxDecoration(
                  color: isGroup
                      ? primary.withOpacity(0.12)
                      : primary.withOpacity(0.08),
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: primary.withOpacity(0.2),
                    width: 0.5,
                  ),
                ),
                child: Center(
                  child: Text(
                    name
                        .substring(
                            0, name.length >= 2 ? 2 : name.length)
                        .toUpperCase(),
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                      color: primary,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(name,
                      style: Theme.of(context)
                          .textTheme
                          .bodyLarge
                          ?.copyWith(
                            fontSize: 14,
                            fontWeight: FontWeight.w500,
                          )),
                    const SizedBox(height: 2),
                    Text(
                      isGroup
                          ? '${channel['member_count'] ?? ''} members'
                          : '1v1',
                      style: Theme.of(context)
                          .textTheme
                          .bodySmall
                          ?.copyWith(fontSize: 11)),
                  ],
                ),
              ),
              if (unreadCount > 0)
                Container(
                  padding: const EdgeInsets.symmetric(
                      horizontal: 7, vertical: 3),
                  decoration: BoxDecoration(
                    color: primary,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    '$unreadCount',
                    style: const TextStyle(
                      fontSize: 10,
                      color: Colors.white,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                )
              else if (isOnline)
                Container(
                  width: 7, height: 7,
                  decoration: BoxDecoration(
                    color: primary,
                    shape: BoxShape.circle,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}