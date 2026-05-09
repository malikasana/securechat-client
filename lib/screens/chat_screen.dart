import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:cryptography/cryptography.dart';
import 'package:vibration/vibration.dart';
import '../keyboard/secure_keyboard.dart';
import '../models/message.dart';
import '../services/websocket_service.dart';
import '../crypto/e2ee_handler.dart';
import '../crypto/double_ratchet.dart';
import '../crypto/sender_key_ratchet.dart';
import '../services/ratchet_storage.dart';

class ChatScreen extends StatefulWidget {
  final String chatId;
  final String chatName;
  final bool isGroup;
  final String myName;
  final String senderId;
  final SimpleKeyPair? myKeyPair;
  final String recipientCurve25519PublicKeyHex;
  final List<Map<String, dynamic>> members;
  final String myCurve25519PublicKeyHex;
  final List<Message> initialMessages;
  final String serverId;
  final String recipientMemberId;
  final SenderKeyState? mySenderKey;
  // HomeScreen passes these so it can restore its own handlers on pop
  final Function(Function(Message)) onRegisterLiveCallback;
  final VoidCallback onUnregisterLiveCallback;

  const ChatScreen({
    super.key,
    required this.chatId,
    required this.chatName,
    required this.isGroup,
    required this.myName,
    required this.senderId,
    this.myKeyPair,
    this.recipientCurve25519PublicKeyHex = '',
    this.members = const [],
    this.myCurve25519PublicKeyHex = '',
    this.initialMessages = const [],
    this.serverId = '',
    this.recipientMemberId = '',
    this.mySenderKey,
    required this.onRegisterLiveCallback,
    required this.onUnregisterLiveCallback,
  });

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

enum DeliveryStatus { sending, delivered, undelivered }

class _ChatScreenState extends State<ChatScreen> {
  late List<Message> _messages;
  final Map<String, DeliveryStatus> _deliveryStatus = {};
  RatchetState? _ratchetState;
  SenderKeyState? _mySenderKey;
  final Map<String, SenderKeyState> _memberSenderKeys = {};
  String _draft = '';
  int _cursorPos = 0;
  bool _keyboardVisible = false;
  final ScrollController _scroll = ScrollController();
  final GlobalKey _draftKey = GlobalKey();

  // Save HomeScreen's onMessage so we can restore it on dispose
  Function(Map<String, dynamic>)? _prevOnMessage;

  @override
  void initState() {
    super.initState();
    _messages = List.from(widget.initialMessages);
    debugPrint('[CHAT] initState: chatId=${widget.chatId}, '
        'initialMessages=${widget.initialMessages.length}');

    final ws = WebSocketService.instance;

    // Save whatever HomeScreen had registered and take ownership of onMessage.
    // This eliminates the race where HomeScreen's callback routing could miss
    // a message during the brief window before _liveChatCallback was set.
    _prevOnMessage = ws.onMessage;
    ws.onMessage = _onRawMessage;

    // Delivery status — safe to own here, HomeScreen never uses these
    ws.onDelivered = (messageId) {
      if (mounted) {
        setState(() => _deliveryStatus[messageId] = DeliveryStatus.delivered);
      }
    };
    ws.onUndelivered = (messageId) {
      if (mounted) {
        setState(() =>
            _deliveryStatus[messageId] = DeliveryStatus.undelivered);
      }
    };

    // Still call the HomeScreen registration so it knows chat is open
    // (HomeScreen uses this to set _liveChatCallback — we no longer call it
    // but the onUnregisterLiveCallback on dispose tells HomeScreen we closed)
    widget.onRegisterLiveCallback((_) {
      // No-op: we handle messages directly via ws.onMessage above
    });

    if (_messages.isNotEmpty) {
      Future.delayed(const Duration(milliseconds: 100), _scrollToBottom);
    }
  }

  @override
  void dispose() {
    debugPrint('[CHAT] dispose: restoring HomeScreen ws.onMessage');
    final ws = WebSocketService.instance;
    // Restore HomeScreen's handler
    ws.onMessage = _prevOnMessage;
    // Clear delivery callbacks — HomeScreen doesn't use them so null is fine
    ws.onDelivered = null;
    ws.onUndelivered = null;
    // Tell HomeScreen chat closed
    widget.onUnregisterLiveCallback();
    super.dispose();
  }

  // Called directly by WebSocketService for every incoming MESSAGE while
  // ChatScreen is mounted. We decrypt here and only display if it's for
  // our channel; otherwise hand it to HomeScreen's previous handler so
  // other channels still get buffered.
  Future<void> _onRawMessage(Map<String, dynamic> payload) async {
    final channelId = payload['channel_id'] as String? ?? '';

    if (channelId != widget.chatId) {
      // Not our channel — let HomeScreen's handler buffer it
      _prevOnMessage?.call(payload);
      return;
    }

    final encryptedBlob =
        payload['encrypted_blob'] as String? ?? '';
    String content = encryptedBlob;

    final senderKeyHex =
        payload['sender_curve25519_public_key'] as String? ?? '';
    final looksLikeHex = encryptedBlob.length >= 80 &&
        RegExp(r'^[0-9a-fA-F]+$').hasMatch(encryptedBlob);

    if (widget.myKeyPair != null &&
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
        content = await E2EEHandler().decrypt(
          encryptedBlob,
          widget.myKeyPair!,
          senderPublicKey,
        );
        debugPrint('[CHAT] decrypted live message');
      } catch (e) {
        debugPrint('[CHAT] decrypt failed: $e');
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

    if (mounted) {
      setState(() => _messages.add(msg));
      Future.delayed(const Duration(milliseconds: 50), _scrollToBottom);
      Vibration.hasVibrator().then((has) {
        if (has == true) Vibration.vibrate(duration: 80);
      });
    }
  }

  Future<void> _loadMemberSenderKeys() async {
    if (widget.serverId.isEmpty) return;
    for (final member in widget.members) {
      final memberId = member['id'] as String? ??
          member['member_id'] as String? ?? '';
      if (memberId == widget.senderId || memberId.isEmpty) continue;
      final state = await SenderKeyStorage.load(
          widget.serverId, widget.chatId, memberId);
      if (state != null) {
        _memberSenderKeys[memberId] = state;
        debugPrint('[CHAT] loaded sender key for $memberId');
      }
    }
  }

  Future<void> _loadRatchetState() async {
    _ratchetState = await RatchetStorage.load(
        widget.serverId, widget.recipientMemberId);
    debugPrint('[CHAT] ratchet state: '
        '${_ratchetState != null ? 'loaded' : 'none yet'}');
  }

  void _handleInput(String letter) {
    setState(() {
      _draft = _draft.substring(0, _cursorPos) +
          letter +
          _draft.substring(_cursorPos);
      _cursorPos += letter.length;
    });
  }

  void _handleBackspace() {
    if (_draft.isEmpty || _cursorPos == 0) return;
    setState(() {
      _draft = _draft.substring(0, _cursorPos - 1) +
          _draft.substring(_cursorPos);
      _cursorPos -= 1;
    });
  }

  void _handleEnter() => _handleInput('\n');

  void _openKeyboard() {
    FocusScope.of(context).unfocus();
    SystemChannels.textInput.invokeMethod('TextInput.hide');
    setState(() => _keyboardVisible = true);
    Future.delayed(const Duration(milliseconds: 150), _scrollToBottom);
  }

  void _closeKeyboard() {
    setState(() => _keyboardVisible = false);
  }

  void _scrollToBottom() {
    if (_scroll.hasClients) {
      _scroll.animateTo(
        _scroll.position.maxScrollExtent,
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOut,
      );
    }
  }

  void _onDraftTap(TapDownDetails details) {
    if (_draft.isEmpty) return;
    final RenderBox? box =
        _draftKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null) return;
    final localPos = box.globalToLocal(details.globalPosition);
    final painter = TextPainter(
      text: TextSpan(text: _draft, style: const TextStyle(fontSize: 14)),
      textDirection: TextDirection.ltr,
    );
    painter.layout(maxWidth: box.size.width);
    final textPos = painter.getPositionForOffset(localPos);
    setState(() => _cursorPos = textPos.offset.clamp(0, _draft.length));
  }

  Future<void> _sendMessage() async {
    if (_draft.trim().isEmpty) return;

    if (!WebSocketService.instance.isConnected) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('you are offline'),
          duration: Duration(seconds: 2),
        ),
      );
      return;
    }

    final msgId   = DateTime.now().millisecondsSinceEpoch.toString();
    final content = _draft.trim();

    setState(() {
      _messages.add(Message(
        id: msgId,
        senderId: widget.senderId,
        senderName: widget.myName,
        content: content,
        timestamp: DateTime.now(),
        isMe: true,
      ));
      _deliveryStatus[msgId] = DeliveryStatus.sending;
      _draft    = '';
      _cursorPos = 0;
    });

    if (widget.isGroup) {
      await _sendGroupMessage(content, msgId);
    } else {
      await _send1v1Message(content, msgId);
    }

    Future.delayed(const Duration(milliseconds: 100), _scrollToBottom);
  }

  Future<void> _send1v1Message(String content, String msgId) async {
    String encryptedBlob = content;
    if (widget.myKeyPair != null &&
        widget.recipientCurve25519PublicKeyHex.isNotEmpty) {
      try {
        final recipientPubKeyBytes = List<int>.generate(
          widget.recipientCurve25519PublicKeyHex.length ~/ 2,
          (i) => int.parse(
              widget.recipientCurve25519PublicKeyHex
                  .substring(i * 2, i * 2 + 2),
              radix: 16),
        );
        final recipientPublicKey = SimplePublicKey(
          recipientPubKeyBytes,
          type: KeyPairType.x25519,
        );
        encryptedBlob = await E2EEHandler().encrypt(
          content,
          widget.myKeyPair!,
          recipientPublicKey,
        );
      } catch (e) {
        debugPrint('[CHAT] encrypt failed: $e');
      }
    }

    WebSocketService.instance.sendMessage(
      channelId: widget.chatId,
      encryptedBlob: encryptedBlob,
      senderId: widget.senderId,
      messageId: msgId,
      senderCurve25519PublicKeyHex: widget.myCurve25519PublicKeyHex,
    );
  }

  Future<void> _sendGroupMessage(String content, String msgId) async {
    if (widget.myKeyPair == null || widget.members.isEmpty) {
      WebSocketService.instance.sendMessage(
        channelId: widget.chatId,
        encryptedBlob: content,
        senderId: widget.senderId,
        messageId: msgId,
        senderCurve25519PublicKeyHex: widget.myCurve25519PublicKeyHex,
      );
      return;
    }

    final List<Map<String, String>> recipients = [];
    final e2ee = E2EEHandler();

    for (final member in widget.members) {
      final memberId  = member['id'] as String? ??
          member['member_id'] as String? ?? '';
      final pubKeyHex = member['curve25519_public_key'] as String? ?? '';
      if (memberId == widget.senderId) continue;
      if (pubKeyHex.isEmpty) continue;

      try {
        final pubKeyBytes = List<int>.generate(
          pubKeyHex.length ~/ 2,
          (i) => int.parse(
              pubKeyHex.substring(i * 2, i * 2 + 2), radix: 16),
        );
        final recipientPublicKey = SimplePublicKey(
          pubKeyBytes,
          type: KeyPairType.x25519,
        );
        final encrypted = await e2ee.encrypt(
          content,
          widget.myKeyPair!,
          recipientPublicKey,
        );
        recipients.add({
          'member_id': memberId,
          'encrypted_blob': encrypted,
        });
      } catch (e) {
        debugPrint('[CHAT] group encrypt failed for $memberId: $e');
      }
    }

    if (recipients.isEmpty) {
      WebSocketService.instance.sendMessage(
        channelId: widget.chatId,
        encryptedBlob: content,
        senderId: widget.senderId,
        messageId: msgId,
        senderCurve25519PublicKeyHex: widget.myCurve25519PublicKeyHex,
      );
      return;
    }

    WebSocketService.instance.sendGroupMessage(
      channelId: widget.chatId,
      senderId: widget.senderId,
      messageId: msgId,
      senderCurve25519PublicKeyHex: widget.myCurve25519PublicKeyHex,
      recipients: recipients,
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark       = Theme.of(context).brightness == Brightness.dark;
    final primary      = Theme.of(context).primaryColor;
    final bottomPadding = MediaQuery.of(context).padding.bottom;

    return Scaffold(
      resizeToAvoidBottomInset: false,
      body: GestureDetector(
        onTap: _closeKeyboard,
        behavior: HitTestBehavior.translucent,
        child: Column(
          children: [
            // ── App bar ──
            Container(
              padding: const EdgeInsets.fromLTRB(8, 48, 16, 12),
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
                    width: 32, height: 32,
                    decoration: BoxDecoration(
                      color: primary.withOpacity(0.12),
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: primary.withOpacity(0.2),
                        width: 0.5,
                      ),
                    ),
                    child: Center(
                      child: Text(
                        widget.chatName
                            .substring(
                                0,
                                widget.chatName.length >= 2
                                    ? 2
                                    : widget.chatName.length)
                            .toUpperCase(),
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w500,
                          color: primary,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(widget.chatName,
                        style: Theme.of(context)
                            .textTheme
                            .bodyLarge
                            ?.copyWith(
                              fontSize: 14,
                              fontWeight: FontWeight.w500,
                            )),
                      Text(
                        widget.isGroup
                            ? 'group · e2ee'
                            : widget.recipientCurve25519PublicKeyHex
                                    .isNotEmpty
                                ? '1v1 · e2ee'
                                : '1v1',
                        style: Theme.of(context)
                            .textTheme
                            .bodySmall
                            ?.copyWith(fontSize: 10)),
                    ],
                  ),
                  const Spacer(),
                  Container(
                    width: 7, height: 7,
                    decoration: BoxDecoration(
                      color: WebSocketService.instance.isConnected
                          ? primary
                          : Colors.grey,
                      shape: BoxShape.circle,
                    ),
                  ),
                ],
              ),
            ),

            // ── Message list ──
            Expanded(
              child: _messages.isEmpty
                  ? Center(
                      child: Text('messages vanish on close',
                        style: Theme.of(context)
                            .textTheme
                            .bodySmall
                            ?.copyWith(fontSize: 11)),
                    )
                  : ListView.builder(
                      controller: _scroll,
                      padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
                      itemCount: _messages.length,
                      itemBuilder: (context, index) =>
                          _buildBubble(
                              _messages[index], isDark, primary),
                    ),
            ),

            // ── Input bar ──
            Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                GestureDetector(
                  onTap: () {},
                  child: Container(
                    padding: EdgeInsets.fromLTRB(
                      12, 8, 12,
                      _keyboardVisible ? 8 : 8 + bottomPadding,
                    ),
                    decoration: BoxDecoration(
                      color:
                          Theme.of(context).appBarTheme.backgroundColor,
                      border: Border(
                        top: BorderSide(
                          color: Theme.of(context).dividerColor,
                          width: 0.5,
                        ),
                      ),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: GestureDetector(
                            onTap: _openKeyboard,
                            onTapDown:
                                _keyboardVisible ? _onDraftTap : null,
                            child: Container(
                              key: _draftKey,
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 14, vertical: 10),
                              decoration: BoxDecoration(
                                color: isDark
                                    ? const Color(0xFF16213E)
                                    : const Color(0xFFF1F5F9),
                                borderRadius: BorderRadius.circular(20),
                                border: Border.all(
                                  color: _keyboardVisible
                                      ? primary.withOpacity(0.4)
                                      : Theme.of(context).dividerColor,
                                  width: 0.5,
                                ),
                              ),
                              child: _buildDraftWithCursor(primary),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        GestureDetector(
                          onTap: _sendMessage,
                          child: Container(
                            width: 36, height: 36,
                            decoration: BoxDecoration(
                              color: primary.withOpacity(0.12),
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: primary.withOpacity(0.3),
                                width: 0.5,
                              ),
                            ),
                            child: Icon(Icons.arrow_upward,
                              size: 16, color: primary),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),

                if (_keyboardVisible)
                  GestureDetector(
                    onTap: () {},
                    child: SecureKeyboard(
                      onTextInput: _handleInput,
                      onBackspace: _handleBackspace,
                      onEnter: _handleEnter,
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildDraftWithCursor(Color primary) {
    if (_draft.isEmpty) {
      return Text('secure input...',
        style: TextStyle(
          color: Theme.of(context).textTheme.bodySmall?.color,
          fontSize: 14,
        ));
    }
    final before =
        _draft.substring(0, _cursorPos.clamp(0, _draft.length));
    final after =
        _draft.substring(_cursorPos.clamp(0, _draft.length));
    return RichText(
      text: TextSpan(
        style: TextStyle(
          color: Theme.of(context).textTheme.bodyLarge?.color,
          fontSize: 14,
        ),
        children: [
          TextSpan(text: before),
          WidgetSpan(
            child:
                Container(width: 1.5, height: 16, color: primary),
          ),
          TextSpan(text: after),
        ],
      ),
    );
  }

  Widget _buildBubble(
      Message msg, bool isDark, Color primary) {
    final status = _deliveryStatus[msg.id];
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        mainAxisAlignment: msg.isMe
            ? MainAxisAlignment.end
            : MainAxisAlignment.start,
        children: [
          Column(
            crossAxisAlignment: msg.isMe
                ? CrossAxisAlignment.end
                : CrossAxisAlignment.start,
            children: [
              Container(
                constraints: BoxConstraints(
                  maxWidth:
                      MediaQuery.of(context).size.width * 0.72,
                ),
                padding: const EdgeInsets.symmetric(
                    horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: msg.isMe
                      ? primary.withOpacity(0.15)
                      : (isDark
                          ? const Color(0xFF1A1A2E)
                          : Colors.white),
                  borderRadius: BorderRadius.only(
                    topLeft: const Radius.circular(12),
                    topRight: const Radius.circular(12),
                    bottomLeft:
                        Radius.circular(msg.isMe ? 12 : 2),
                    bottomRight:
                        Radius.circular(msg.isMe ? 2 : 12),
                  ),
                  border: Border.all(
                    color: msg.isMe
                        ? primary.withOpacity(0.2)
                        : Theme.of(context).dividerColor,
                    width: 0.5,
                  ),
                ),
                child: Text(msg.content,
                  style: Theme.of(context)
                      .textTheme
                      .bodyMedium
                      ?.copyWith(fontSize: 14)),
              ),
              if (msg.isMe && status != null)
                Padding(
                  padding: const EdgeInsets.only(top: 3, right: 2),
                  child: _buildStatus(status),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildStatus(DeliveryStatus status) {
    switch (status) {
      case DeliveryStatus.sending:
        return Text('sending...',
          style: TextStyle(
            fontSize: 9,
            color: Theme.of(context).textTheme.bodySmall?.color,
          ));
      case DeliveryStatus.delivered:
        return Text('✓ delivered',
          style: TextStyle(
            fontSize: 9,
            color: Theme.of(context).primaryColor,
          ));
      case DeliveryStatus.undelivered:
        return Text('⚠ not delivered',
          style: const TextStyle(
            fontSize: 9,
            color: Color(0xFFf87171),
          ));
    }
  }
}