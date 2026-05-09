import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'dart:convert';
import '../models/server.dart';
import '../services/storage_service.dart';
import '../services/auth_service.dart';
import '../services/websocket_service.dart';
import '../services/background_service_manager.dart';
import '../services/ratchet_storage.dart';
import '../crypto/sender_key_ratchet.dart';
import '../crypto/rsa_handler.dart';
import 'lock_screen.dart';
import 'servers_screen.dart';

class SettingsScreen extends StatefulWidget {
  final VoidCallback onToggleTheme;
  final Server? server;

  const SettingsScreen({
    super.key,
    required this.onToggleTheme,
    this.server,
  });

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  int _autoLock = 30;
  bool _isDark = true;
  bool _hasPin = false;
  bool _biometricAvailable = false;
  bool _requestsLocked = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final lock = await StorageService.getAutoLock();
    final dark = await StorageService.getTheme();
    final hasPin = await StorageService.hasPin();
    final hasBio = await AuthService.isBiometricAvailable();
    setState(() {
      _autoLock = lock;
      _isDark = dark;
      _hasPin = hasPin;
      _biometricAvailable = hasBio;
    });

    if (widget.server != null) {
      try {
        final res = await http.get(
          Uri.parse('${widget.server!.url}/api/status'),
        ).timeout(const Duration(seconds: 8));
        if (res.statusCode == 200) {
          final body = jsonDecode(res.body);
          if (mounted) {
            setState(() => _requestsLocked = body['requests_locked'] ?? false);
          }
        }
      } catch (_) {}
    }
  }

  String _maskUrl(String url) {
    if (url.length <= 12) return url;
    return '${url.substring(0, 12)}...';
  }

  Future<void> _copyServerUrl() async {
    if (widget.server == null) return;
    await Clipboard.setData(ClipboardData(text: widget.server!.url));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
          content: Text('Server URL copied'),
          duration: Duration(seconds: 2)),
    );
  }

  Future<void> _viewPublicKey() async {
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        backgroundColor: Theme.of(context).scaffoldBackgroundColor,
        title: const Text('Your public key', style: TextStyle(fontSize: 15)),
        content: SelectableText(
          widget.server?.rsaPublicKey ?? 'No server connected.',
          style: const TextStyle(fontSize: 10, fontFamily: 'monospace'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('close'),
          ),
        ],
      ),
    );
  }

  Future<void> _handlePinTap() async {
    if (!_hasPin) {
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => LockScreen(
            onToggleTheme: widget.onToggleTheme,
            isSettingPin: true,
            onPinSet: () {
              Navigator.pop(context);
              setState(() => _hasPin = true);
            },
          ),
        ),
      );
    } else {
      final action = await showDialog<String>(
        context: context,
        builder: (_) => AlertDialog(
          backgroundColor: Theme.of(context).scaffoldBackgroundColor,
          title: const Text('App lock', style: TextStyle(fontSize: 15)),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, 'change'),
              child: const Text('change PIN'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context, 'remove'),
              child: const Text('remove PIN',
                  style: TextStyle(color: Color(0xFFf87171))),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('cancel'),
            ),
          ],
        ),
      );
      if (action == 'change') {
        await Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => LockScreen(
              onToggleTheme: widget.onToggleTheme,
              isSettingPin: true,
              onPinSet: () => Navigator.pop(context),
            ),
          ),
        );
      } else if (action == 'remove') {
        await StorageService.deletePin();
        setState(() => _hasPin = false);
      }
    }
  }

  Future<void> _toggleLockRequests() async {
    if (widget.server == null) return;
    if (!WebSocketService.instance.isConnected) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('You must be online.')),
      );
      return;
    }
    try {
      final headers = RsaHandler.buildAuthHeaders(
        widget.server!.memberId,
        widget.server!.rsaPrivateKey,
      );
      final res = await http.post(
        Uri.parse('${widget.server!.url}/api/lock-requests'),
        headers: headers,
        body: jsonEncode({'locked': !_requestsLocked}),
      );
      if (res.statusCode == 200) {
        setState(() => _requestsLocked = !_requestsLocked);
      }
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Failed to update lock.')),
      );
    }
  }

  Future<void> _leaveServer() async {
    if (widget.server == null) return;
    if (!WebSocketService.instance.isConnected) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('You must be online to leave.')),
      );
      return;
    }
    final confirm = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        backgroundColor: Theme.of(context).scaffoldBackgroundColor,
        title: const Text('Leave server?', style: TextStyle(fontSize: 15)),
        content: const Text(
          'You will be permanently removed. Cannot be undone.',
          style: TextStyle(fontSize: 13),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('leave',
                style: TextStyle(color: Color(0xFFf87171))),
          ),
        ],
      ),
    );
    if (confirm != true) return;
    try {
      final headers = RsaHandler.buildAuthHeaders(
        widget.server!.memberId,
        widget.server!.rsaPrivateKey,
      );
      await http.delete(
        Uri.parse(
            '${widget.server!.url}/api/members/${widget.server!.memberId}'),
        headers: headers,
      );
    } catch (_) {}
    await RatchetStorage.deleteAll(widget.server!.id);
    await SenderKeyStorage.deleteAll(widget.server!.id);
    await StorageService.removeServer(widget.server!.id);
    if (!mounted) return;
    Navigator.pushAndRemoveUntil(
      context,
      MaterialPageRoute(
        builder: (_) => ServersScreen(onToggleTheme: widget.onToggleTheme),
      ),
      (_) => false,
    );
  }

  Future<void> _wipeEverything() async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        backgroundColor: Theme.of(context).scaffoldBackgroundColor,
        title:
            const Text('Wipe everything?', style: TextStyle(fontSize: 15)),
        content: const Text(
          'Deletes all data, servers, keys and settings. Cannot be undone.',
          style: TextStyle(fontSize: 13),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('wipe',
                style: TextStyle(color: Color(0xFFf87171))),
          ),
        ],
      ),
    );
    if (confirm == true) {
      // Stop background service and disconnect WebSocket before wipe
      await BackgroundServiceManager.instance.stopAll();
      WebSocketService.instance.disconnect();
      await StorageService.wipeAll();
      if (!mounted) return;
      Navigator.pushAndRemoveUntil(
        context,
        MaterialPageRoute(
          builder: (_) => ServersScreen(onToggleTheme: widget.onToggleTheme),
        ),
        (_) => false,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final primary = Theme.of(context).primaryColor;
    final hasServer = widget.server != null;

    return Scaffold(
      body: Column(
        children: [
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
                Text(
                  hasServer ? 'server info' : 'settings',
                  style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                    fontSize: 15,
                    fontWeight: FontWeight.w500,
                  )),
              ],
            ),
          ),

          Expanded(
            child: ListView(
              padding: const EdgeInsets.symmetric(vertical: 8),
              children: [

                if (hasServer) ...[
                  _buildSection('SERVER'),
                  _buildItem(
                    label: 'server name',
                    value: widget.server!.name,
                  ),
                  _buildItem(
                    label: 'server url',
                    value: _maskUrl(widget.server!.url),
                    onTap: _copyServerUrl,
                    hint: 'tap to copy',
                  ),
                  _buildItem(
                    label: 'your display name',
                    value: widget.server!.displayName,
                  ),
                  _buildItem(
                    label: 'your public key',
                    value: 'view',
                    onTap: _viewPublicKey,
                    showArrow: true,
                  ),
                  _buildItem(
                    label: 'join requests',
                    value: _requestsLocked ? 'LOCKED' : 'OPEN',
                    valueColor: _requestsLocked
                        ? const Color(0xFFf87171)
                        : primary,
                    onTap: _toggleLockRequests,
                  ),
                  _buildSection('DANGER'),
                  _buildItem(
                    label: 'leave server',
                    isDestructive: true,
                    onTap: _leaveServer,
                    showArrow: true,
                  ),
                ],

                if (!hasServer) ...[
                  _buildSection('SECURITY'),
                  _buildItem(
                    label: 'app lock',
                    value: _hasPin ? 'ON' : 'OFF',
                    valueColor: _hasPin ? primary : null,
                    onTap: _handlePinTap,
                    showArrow: true,
                  ),
              
                  _buildItem(
                    label: 'auto lock',
                    value: _autoLock == 30
                        ? '30s'
                        : _autoLock == 60
                            ? '1 min'
                            : '2 min',
                    onTap: () async {
                      final options = [30, 60, 120];
                      final idx = options.indexOf(_autoLock);
                      final next = options[(idx + 1) % options.length];
                      await StorageService.saveAutoLock(next);
                      setState(() => _autoLock = next);
                    },
                  ),
                  _buildItem(
                    label: 'theme',
                    value: isDark ? 'dark' : 'light',
                    onTap: () {
                      widget.onToggleTheme();
                      setState(() => _isDark = !_isDark);
                    },
                  ),
                  _buildSection('DANGER'),
                  _buildItem(
                    label: 'wipe everything',
                    isDestructive: true,
                    onTap: _wipeEverything,
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSection(String title) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
      child: Text(title,
        style: Theme.of(context).textTheme.bodySmall?.copyWith(
          fontSize: 9,
          letterSpacing: 1.5,
        )),
    );
  }

  Widget _buildItem({
    required String label,
    String? value,
    Color? valueColor,
    VoidCallback? onTap,
    bool isDestructive = false,
    bool showArrow = false,
    String? hint,
  }) {
    return GestureDetector(
      onTap: onTap,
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
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(label,
                    style: TextStyle(
                      fontSize: 13,
                      color: isDestructive
                          ? const Color(0xFFf87171)
                          : Theme.of(context).textTheme.bodyLarge?.color,
                    )),
                  if (hint != null)
                    Text(hint,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        fontSize: 10,
                      )),
                ],
              ),
            ),
            if (value != null)
              Text(value,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  fontSize: 11,
                  color: valueColor,
                )),
            if (showArrow)
              Icon(Icons.chevron_right,
                size: 16,
                color: Theme.of(context).textTheme.bodySmall?.color),
          ],
        ),
      ),
    );
  }
}