import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'dart:async';
import 'theme/app_theme.dart';
import 'services/storage_service.dart';
import 'services/security_service.dart';
import 'services/background_message_service.dart';
import 'screens/servers_screen.dart';
import 'screens/lock_screen.dart';
import 'widgets/accessibility_guard.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);

  // Initialize background service configuration
  await initializeBackgroundService();

  final isDark = await StorageService.getTheme();
  final hasPin = await StorageService.hasPin();
  final autoLock = await StorageService.getAutoLock();

  runApp(SecureChat(
    isDark: isDark,
    hasPin: hasPin,
    autoLockSeconds: autoLock,
  ));
}

class SecureChat extends StatefulWidget {
  final bool isDark;
  final bool hasPin;
  final int autoLockSeconds;

  const SecureChat({
    super.key,
    required this.isDark,
    required this.hasPin,
    required this.autoLockSeconds,
  });

  @override
  State<SecureChat> createState() => _SecureChatState();
}

class _SecureChatState extends State<SecureChat>
    with WidgetsBindingObserver {
  late bool _isDark;
  late bool _showLock;
  late bool _hasPin;
  late int _autoLockSeconds;
  DateTime? _backgroundedAt;

  @override
  void initState() {
    super.initState();
    _isDark = widget.isDark;
    _hasPin = widget.hasPin;
    _autoLockSeconds = widget.autoLockSeconds;
    _showLock = _hasPin;
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) async {
    if (state == AppLifecycleState.paused) {
      SecurityService.clearClipboard();
      _backgroundedAt = DateTime.now();
    }

    if (state == AppLifecycleState.resumed) {
      _hasPin = await StorageService.hasPin();
      _autoLockSeconds = await StorageService.getAutoLock();

      if (_backgroundedAt != null && _hasPin) {
        final elapsed = DateTime.now()
            .difference(_backgroundedAt!)
            .inSeconds;
        if (elapsed >= _autoLockSeconds) {
          setState(() => _showLock = true);
        }
      }
      _backgroundedAt = null;
    }
  }

  void toggleTheme() {
    setState(() => _isDark = !_isDark);
    StorageService.saveTheme(_isDark);
  }

  void _onUnlocked() {
    setState(() => _showLock = false);
  }

  Widget _getScreen() {
    if (_hasPin && _showLock) {
      return LockScreen(
        onToggleTheme: toggleTheme,
        onUnlocked: _onUnlocked,
      );
    }
    return ServersScreen(onToggleTheme: toggleTheme);
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'SecureChat',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light(),
      darkTheme: AppTheme.dark(),
      themeMode: _isDark ? ThemeMode.dark : ThemeMode.light,
      home: AccessibilityGuard(
        child: _getScreen(),
      ),
    );
  }
}