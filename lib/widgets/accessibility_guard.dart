import 'package:flutter/material.dart';
import '../services/security_service.dart';

class AccessibilityGuard extends StatefulWidget {
  final Widget child;

  const AccessibilityGuard({super.key, required this.child});

  @override
  State<AccessibilityGuard> createState() => _AccessibilityGuardState();
}

class _AccessibilityGuardState extends State<AccessibilityGuard>
    with WidgetsBindingObserver {
  bool _threatDetected = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _check();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _check();
    }
  }

  Future<void> _check() async {
    final count = await SecurityService.checkAccessibilityServices();
    if (mounted) {
      setState(() => _threatDetected = count > 0);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_threatDetected) {
      return _buildWarningScreen(context);
    }
    return widget.child;
  }

  Widget _buildWarningScreen(BuildContext context) {
    final primary = Theme.of(context).primaryColor;
    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                width: 60, height: 60,
                decoration: BoxDecoration(
                  color: const Color(0xFFf87171).withOpacity(0.1),
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: const Color(0xFFf87171).withOpacity(0.3),
                    width: 0.5,
                  ),
                ),
                child: const Center(
                  child: Icon(
                    Icons.warning_amber_outlined,
                    color: Color(0xFFf87171),
                    size: 28,
                  ),
                ),
              ),
              const SizedBox(height: 24),
              Text('security warning',
                style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                  fontSize: 18,
                  fontWeight: FontWeight.w500,
                )),
              const SizedBox(height: 12),
              Text(
                'A third party accessibility service is running on your device. This could intercept your input. Please disable it before using SecureChat.',
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  fontSize: 13,
                  height: 1.6,
                ),
              ),
              const SizedBox(height: 32),
              GestureDetector(
                onTap: _check,
                child: Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  decoration: BoxDecoration(
                    color: primary.withOpacity(0.12),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: primary.withOpacity(0.3),
                      width: 0.5,
                    ),
                  ),
                  child: Center(
                    child: Text('check again',
                      style: TextStyle(
                        color: primary,
                        fontSize: 12,
                        letterSpacing: 1.5,
                        fontWeight: FontWeight.w500,
                      )),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}