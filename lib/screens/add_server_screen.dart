import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:uuid/uuid.dart';
import 'package:cryptography/cryptography.dart';
import 'dart:convert';
import '../models/server.dart';
import '../services/storage_service.dart';
import '../crypto/rsa_handler.dart';
import '../keyboard/secure_keyboard.dart';
import 'home_screen.dart';
import 'waiting_screen.dart';

class AddServerScreen extends StatefulWidget {
  final VoidCallback onToggleTheme;

  const AddServerScreen({super.key, required this.onToggleTheme});

  @override
  State<AddServerScreen> createState() => _AddServerScreenState();
}

class _AddServerScreenState extends State<AddServerScreen> {
  int _mode = 0;

  String _serverUrl = '';
  String _displayName = '';
  String _founderKey = '';

  int _urlCursor = 0;
  int _nameCursor = 0;
  int _keyCursor = 0;

  final GlobalKey _urlKey = GlobalKey();
  final GlobalKey _nameKey = GlobalKey();
  final GlobalKey _keyKey = GlobalKey();

  String _activeField = '';
  bool _keyboardVisible = false;
  bool _loading = false;
  String _error = '';
  String _progressMessage = '';

  final ScrollController _scroll = ScrollController();

  String _getFieldValue(String field) {
    switch (field) {
      case 'url': return _serverUrl;
      case 'name': return _displayName;
      case 'key': return _founderKey;
      default: return '';
    }
  }

  int _getCursor(String field) {
    switch (field) {
      case 'url': return _urlCursor;
      case 'name': return _nameCursor;
      case 'key': return _keyCursor;
      default: return 0;
    }
  }

  GlobalKey _getKey(String field) {
    switch (field) {
      case 'url': return _urlKey;
      case 'name': return _nameKey;
      case 'key': return _keyKey;
      default: return _urlKey;
    }
  }

  void _setFieldValue(String field, String value) {
    switch (field) {
      case 'url': _serverUrl = value; break;
      case 'name': _displayName = value; break;
      case 'key': _founderKey = value; break;
    }
  }

  void _setCursor(String field, int pos) {
    switch (field) {
      case 'url': _urlCursor = pos; break;
      case 'name': _nameCursor = pos; break;
      case 'key': _keyCursor = pos; break;
    }
  }

  void _clearFields() {
    _serverUrl = '';
    _displayName = '';
    _founderKey = '';
    _urlCursor = 0;
    _nameCursor = 0;
    _keyCursor = 0;
    _error = '';
    _progressMessage = '';
  }

  void _handleInput(String letter) {
    setState(() {
      final val = _getFieldValue(_activeField);
      final cur = _getCursor(_activeField);
      final newVal = val.substring(0, cur) + letter + val.substring(cur);
      _setFieldValue(_activeField, newVal);
      _setCursor(_activeField, cur + letter.length);
    });
  }

  void _handleBackspace() {
    setState(() {
      final val = _getFieldValue(_activeField);
      final cur = _getCursor(_activeField);
      if (val.isEmpty || cur == 0) return;
      final newVal = val.substring(0, cur - 1) + val.substring(cur);
      _setFieldValue(_activeField, newVal);
      _setCursor(_activeField, cur - 1);
    });
  }

  void _handleEnter() => _closeKeyboard();

  void _openKeyboard(String field) {
    FocusScope.of(context).unfocus();
    SystemChannels.textInput.invokeMethod('TextInput.hide');
    setState(() {
      _activeField = field;
      _keyboardVisible = true;
      _error = '';
    });
  }

  void _closeKeyboard() {
    setState(() {
      _keyboardVisible = false;
      _activeField = '';
    });
  }

  void _onFieldTap(String field, TapDownDetails details) {
    final value = _getFieldValue(field);
    if (value.isEmpty) return;
    final key = _getKey(field);
    final RenderBox? box = key.currentContext?.findRenderObject() as RenderBox?;
    if (box == null) return;
    final localPos = box.globalToLocal(details.globalPosition);
    final painter = TextPainter(
      text: TextSpan(text: value, style: const TextStyle(fontSize: 14)),
      textDirection: TextDirection.ltr,
    );
    painter.layout(maxWidth: box.size.width);
    final textPos = painter.getPositionForOffset(localPos);
    setState(() => _setCursor(field, textPos.offset.clamp(0, value.length)));
  }

  void _setProgress(String message) {
    setState(() => _progressMessage = message);
  }

  Future<void> _pasteFromClipboard(String field) async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    if (data?.text == null) return;
    final text = data!.text!.trim();
    setState(() {
      final cur = _getCursor(field);
      final val = _getFieldValue(field);
      final newVal = val.substring(0, cur) + text + val.substring(cur);
      _setFieldValue(field, newVal);
      _setCursor(field, cur + text.length);
    });
  }

  void _goBack() {
    if (_keyboardVisible) {
      _closeKeyboard();
      Future.delayed(const Duration(milliseconds: 50), () {
        if (mounted) setState(() {
          _mode = 0;
          _clearFields();
        });
      });
    } else {
      setState(() {
        _mode = 0;
        _clearFields();
      });
    }
  }

  Future<Map<String, dynamic>?> _fetchServerStatus(String url) async {
    try {
      final res = await http.get(
        Uri.parse('$url/api/status'),
      ).timeout(const Duration(seconds: 10));
      if (res.statusCode == 200) return jsonDecode(res.body);
      return null;
    } catch (_) {
      return null;
    }
  }

  Future<void> _foundServer() async {
    if (_serverUrl.trim().isEmpty) {
      setState(() => _error = 'Server URL is required.');
      return;
    }
    if (_displayName.trim().isEmpty) {
      setState(() => _error = 'Display name is required.');
      return;
    }
    if (_founderKey.trim().isEmpty) {
      setState(() => _error = 'Founder key is required.');
      return;
    }

    setState(() { _loading = true; _error = ''; });

    _setProgress('Contacting server...');
    final url = _serverUrl.trim();
    final status = await _fetchServerStatus(url);
    if (status == null) {
      setState(() { _loading = false; _error = 'Cannot reach server.'; _progressMessage = ''; });
      return;
    }
    if (status['founder_set'] == true) {
      setState(() { _loading = false; _error = 'Server already has a founder.'; _progressMessage = ''; });
      return;
    }

    _setProgress('Generating secure identity keys...\nThis may take 30-60 seconds.');
    await Future.delayed(const Duration(milliseconds: 50));
    final rsaKeyPair = await Future(() => RsaHandler.generateKeyPair());
    final rsaPublicKeyStr = RsaHandler.publicKeyToString(rsaKeyPair.publicKey);
    final rsaPrivateKeyStr = RsaHandler.privateKeyToString(rsaKeyPair.privateKey);
    final memberId = const Uuid().v4();

    _setProgress('Generating encryption keys...');
    final x25519 = X25519();
    final curve25519KeyPair = await x25519.newKeyPair();
    final curve25519PubKey = await curve25519KeyPair.extractPublicKey();
    final curve25519PubKeyHex = curve25519PubKey.bytes
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
    final curve25519PrivKeyStr = base64.encode(
        await curve25519KeyPair.extractPrivateKeyBytes());

    _setProgress('Registering with server...');
    try {
      final res = await http.post(
        Uri.parse('$url/api/register'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'id': memberId,
          'display_name': _displayName.trim(),
          'public_key': rsaPublicKeyStr,
          'founder_key': _founderKey.trim(),
          'curve25519_public_key': curve25519PubKeyHex,
        }),
      );

      if (res.statusCode == 200) {
        _setProgress('Saving server data...');
        final server = Server(
          id: const Uuid().v4(),
          url: url,
          name: status['server_name'] ?? url,
          memberId: memberId,
          displayName: _displayName.trim(),
          rsaPrivateKey: rsaPrivateKeyStr,
          rsaPublicKey: rsaPublicKeyStr,
          curve25519PrivateKey: curve25519PrivKeyStr,
          curve25519PublicKey: curve25519PubKeyHex,
          isFounder: true,
          joinedAt: DateTime.now().millisecondsSinceEpoch,
        );
        await StorageService.addServer(server);
        if (!mounted) return;
        Navigator.pushReplacement(
          context,
          MaterialPageRoute(
            builder: (_) => HomeScreen(
              server: server,
              onToggleTheme: widget.onToggleTheme,
            ),
          ),
        );
      } else {
        final body = jsonDecode(res.body);
        setState(() {
          _loading = false;
          _progressMessage = '';
          _error = body['error'] ?? 'Registration failed.';
        });
      }
    } catch (_) {
      setState(() { _loading = false; _progressMessage = ''; _error = 'Connection failed.'; });
    }
  }

  Future<void> _joinServer() async {
    if (_serverUrl.trim().isEmpty) {
      setState(() => _error = 'Server URL is required.');
      return;
    }
    if (_displayName.trim().isEmpty) {
      setState(() => _error = 'Display name is required.');
      return;
    }

    setState(() { _loading = true; _error = ''; });

    _setProgress('Contacting server...');
    final url = _serverUrl.trim();
    final status = await _fetchServerStatus(url);
    if (status == null) {
      setState(() { _loading = false; _error = 'Cannot reach server.'; _progressMessage = ''; });
      return;
    }
    if (status['founder_set'] != true) {
      setState(() { _loading = false; _error = 'Server has no founder yet.'; _progressMessage = ''; });
      return;
    }

    _setProgress('Generating secure identity keys...\nThis may take 30-60 seconds.');
    await Future.delayed(const Duration(milliseconds: 50));
    final rsaKeyPair = await Future(() => RsaHandler.generateKeyPair());
    final rsaPublicKeyStr = RsaHandler.publicKeyToString(rsaKeyPair.publicKey);
    final rsaPrivateKeyStr = RsaHandler.privateKeyToString(rsaKeyPair.privateKey);
    final memberId = const Uuid().v4();

    _setProgress('Generating encryption keys...');
    final x25519 = X25519();
    final curve25519KeyPair = await x25519.newKeyPair();
    final curve25519PubKey = await curve25519KeyPair.extractPublicKey();
    final curve25519PubKeyHex = curve25519PubKey.bytes
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
    final curve25519PrivKeyStr = base64.encode(
        await curve25519KeyPair.extractPrivateKeyBytes());

    _setProgress('Sending join request...');
    try {
      final res = await http.post(
        Uri.parse('$url/api/join-request'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'id': memberId,
          'display_name': _displayName.trim(),
          'public_key': rsaPublicKeyStr,
          'curve25519_public_key': curve25519PubKeyHex,
        }),
      );

      if (res.statusCode == 200) {
        _setProgress('Request sent. Waiting for approval...');
        final body = jsonDecode(res.body);
        final requestId = body['request_id'];
        final pendingServer = Server(
          id: const Uuid().v4(),
          url: url,
          name: status['server_name'] ?? url,
          memberId: memberId,
          displayName: _displayName.trim(),
          rsaPrivateKey: rsaPrivateKeyStr,
          rsaPublicKey: rsaPublicKeyStr,
          curve25519PrivateKey: curve25519PrivKeyStr,
          curve25519PublicKey: curve25519PubKeyHex,
          isFounder: false,
          joinedAt: DateTime.now().millisecondsSinceEpoch,
        );
        await StorageService.addServer(pendingServer);
        await StorageService.savePendingRequest(
          serverId: pendingServer.id,
          requestId: requestId,
        );
        if (!mounted) return;
        Navigator.pushReplacement(
          context,
          MaterialPageRoute(
            builder: (_) => WaitingScreen(
              server: pendingServer,
              requestId: requestId,
              onToggleTheme: widget.onToggleTheme,
            ),
          ),
        );
      } else {
        final body = jsonDecode(res.body);
        setState(() {
          _loading = false;
          _progressMessage = '';
          _error = body['error'] ?? 'Request failed.';
        });
      }
    } catch (_) {
      setState(() { _loading = false; _progressMessage = ''; _error = 'Connection failed.'; });
    }
  }

  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).primaryColor;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return PopScope(
      canPop: !_keyboardVisible && _mode == 0,
      onPopInvoked: (didPop) {
        if (!didPop) {
          if (_keyboardVisible) {
            _closeKeyboard();
          } else if (_mode != 0) {
            setState(() {
              _mode = 0;
              _clearFields();
            });
          }
        }
      },
      child: Scaffold(
        resizeToAvoidBottomInset: false,
        body: Stack(
          children: [
            GestureDetector(
              onTap: _closeKeyboard,
              behavior: HitTestBehavior.translucent,
              child: Column(
                children: [
                  Expanded(
                    child: SingleChildScrollView(
                      controller: _scroll,
                      padding: EdgeInsets.fromLTRB(
                        24, 80, 24,
                        _keyboardVisible ? 340 : 24,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(children: [
                            Container(
                              width: 8, height: 8,
                              decoration: BoxDecoration(
                                color: primary,
                                shape: BoxShape.circle,
                              ),
                            ),
                            const SizedBox(width: 8),
                            Text('SECURECHAT',
                              style: TextStyle(
                                fontSize: 11,
                                color: primary,
                                letterSpacing: 2,
                                fontWeight: FontWeight.w500,
                              )),
                          ]),
                          const SizedBox(height: 32),

                          if (_mode == 0) ...[
                            Text('add server',
                              style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                                fontSize: 24,
                                fontWeight: FontWeight.w500,
                              )),
                            const SizedBox(height: 6),
                            Text('how do you want to connect?',
                              style: Theme.of(context).textTheme.bodySmall),
                            const SizedBox(height: 40),
                            _buildModeButton(
                              title: 'FOUND A SERVER',
                              subtitle: 'I deployed it — I have the founder key',
                              onTap: () => setState(() => _mode = 1),
                              primary: primary,
                            ),
                            const SizedBox(height: 12),
                            _buildModeButton(
                              title: 'JOIN A SERVER',
                              subtitle: 'Someone invited me — I need approval',
                              onTap: () => setState(() => _mode = 2),
                              primary: primary,
                            ),
                          ],

                          if (_mode == 1) ...[
                            Row(children: [
                              GestureDetector(
                                onTap: _goBack,
                                child: Icon(Icons.arrow_back_ios,
                                  size: 16,
                                  color: Theme.of(context).textTheme.bodySmall?.color),
                              ),
                              const SizedBox(width: 8),
                              Text('found a server',
                                style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                                  fontSize: 20,
                                  fontWeight: FontWeight.w500,
                                )),
                            ]),
                            const SizedBox(height: 24),
                            _buildLabel('SERVER URL'),
                            const SizedBox(height: 6),
                            _buildField('url', _serverUrl, _urlCursor,
                                'https://your-server.onrender.com', isDark, primary),
                            const SizedBox(height: 16),
                            _buildLabel('DISPLAY NAME'),
                            const SizedBox(height: 6),
                            _buildField('name', _displayName, _nameCursor,
                                'How others see you', isDark, primary),
                            const SizedBox(height: 16),
                            _buildLabel('FOUNDER KEY'),
                            const SizedBox(height: 6),
                            _buildField('key', _founderKey, _keyCursor,
                                'Secret key from server .env', isDark, primary),
                            const SizedBox(height: 24),
                            if (_error.isNotEmpty) _buildError(),
                            _buildSubmitButton('REGISTER AS FOUNDER', _foundServer, primary),
                          ],

                          if (_mode == 2) ...[
                            Row(children: [
                              GestureDetector(
                                onTap: _goBack,
                                child: Icon(Icons.arrow_back_ios,
                                  size: 16,
                                  color: Theme.of(context).textTheme.bodySmall?.color),
                              ),
                              const SizedBox(width: 8),
                              Text('join a server',
                                style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                                  fontSize: 20,
                                  fontWeight: FontWeight.w500,
                                )),
                            ]),
                            const SizedBox(height: 24),
                            _buildLabel('SERVER URL'),
                            const SizedBox(height: 6),
                            _buildField('url', _serverUrl, _urlCursor,
                                'https://your-server.onrender.com', isDark, primary),
                            const SizedBox(height: 16),
                            _buildLabel('DISPLAY NAME'),
                            const SizedBox(height: 6),
                            _buildField('name', _displayName, _nameCursor,
                                'How others see you', isDark, primary),
                            const SizedBox(height: 24),
                            if (_error.isNotEmpty) _buildError(),
                            _buildSubmitButton('REQUEST TO JOIN', _joinServer, primary),
                          ],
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
            ),

            if (_loading)
              Container(
                color: Colors.black.withOpacity(0.7),
                child: Center(
                  child: Container(
                    margin: const EdgeInsets.symmetric(horizontal: 40),
                    padding: const EdgeInsets.all(24),
                    decoration: BoxDecoration(
                      color: Theme.of(context).scaffoldBackgroundColor,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(
                        color: primary.withOpacity(0.2),
                        width: 0.5,
                      ),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        SizedBox(
                          width: 28, height: 28,
                          child: CircularProgressIndicator(
                            color: primary,
                            strokeWidth: 1.5,
                          ),
                        ),
                        const SizedBox(height: 16),
                        Text(
                          _progressMessage,
                          textAlign: TextAlign.center,
                          style: Theme.of(context).textTheme.bodySmall?.copyWith(
                            fontSize: 12,
                            height: 1.6,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildModeButton({
    required String title,
    required String subtitle,
    required VoidCallback onTap,
    required Color primary,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: primary.withOpacity(0.06),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: primary.withOpacity(0.2), width: 0.5),
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title,
                    style: TextStyle(
                      fontSize: 12,
                      color: primary,
                      letterSpacing: 1.5,
                      fontWeight: FontWeight.w500,
                    )),
                  const SizedBox(height: 4),
                  Text(subtitle,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      fontSize: 11,
                    )),
                ],
              ),
            ),
            Icon(Icons.chevron_right,
              size: 18, color: primary.withOpacity(0.5)),
          ],
        ),
      ),
    );
  }

  Widget _buildLabel(String text) {
    return Text(text,
      style: TextStyle(
        fontSize: 9,
        color: Theme.of(context).textTheme.bodySmall?.color,
        letterSpacing: 1.5,
      ));
  }

  Widget _buildField(String field, String value, int cursor,
      String hint, bool isDark, Color primary) {
    final isActive = _activeField == field && _keyboardVisible;
    final key = _getKey(field);

    return GestureDetector(
      onTap: () => _openKeyboard(field),
      onTapDown: isActive ? (details) => _onFieldTap(field, details) : null,
      child: Container(
        key: key,
        width: double.infinity,
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: isDark ? const Color(0xFF16213E) : Colors.white,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: isActive
                ? primary.withOpacity(0.4)
                : Theme.of(context).dividerColor,
            width: 0.5,
          ),
        ),
        child: Row(
          children: [
            Expanded(
              child: value.isEmpty
                  ? Text(hint,
                      style: TextStyle(
                        color: Theme.of(context).textTheme.bodySmall?.color,
                        fontSize: 14,
                      ))
                  : _buildTextWithCursor(value, cursor, isActive, primary),
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                GestureDetector(
                  onTap: () => _pasteFromClipboard(field),
                  child: Padding(
                    padding: const EdgeInsets.only(left: 8),
                    child: Icon(
                      Icons.content_paste_outlined,
                      size: 16,
                      color: primary.withOpacity(0.5),
                    ),
                  ),
                ),
                if (value.isNotEmpty)
                  GestureDetector(
                    onTap: () {
                      setState(() {
                        _setFieldValue(field, '');
                        _setCursor(field, 0);
                      });
                    },
                    child: Padding(
                      padding: const EdgeInsets.only(left: 8),
                      child: Icon(
                        Icons.close,
                        size: 16,
                        color: primary.withOpacity(0.5),
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTextWithCursor(
      String value, int cursor, bool showCursor, Color primary) {
    final before = value.substring(0, cursor.clamp(0, value.length));
    final after = value.substring(cursor.clamp(0, value.length));

    return RichText(
      text: TextSpan(
        style: TextStyle(
          color: Theme.of(context).textTheme.bodyLarge?.color,
          fontSize: 14,
        ),
        children: [
          TextSpan(text: before),
          if (showCursor)
            WidgetSpan(
              child: Container(
                width: 1.5,
                height: 16,
                color: primary,
              ),
            ),
          TextSpan(text: after),
        ],
      ),
    );
  }

  Widget _buildError() {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Text(_error,
        style: const TextStyle(color: Color(0xFFf87171), fontSize: 11)),
    );
  }

  Widget _buildSubmitButton(
      String label, VoidCallback onTap, Color primary) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(vertical: 14),
        decoration: BoxDecoration(
          color: primary.withOpacity(0.12),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: primary.withOpacity(0.3), width: 0.5),
        ),
        child: Center(
          child: Text(label,
            style: TextStyle(
              color: primary,
              fontSize: 12,
              letterSpacing: 2,
              fontWeight: FontWeight.w500,
            )),
        ),
      ),
    );
  }
}