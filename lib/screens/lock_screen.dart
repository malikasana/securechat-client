import 'package:flutter/material.dart';
import '../services/storage_service.dart';
import 'servers_screen.dart';

class LockScreen extends StatefulWidget {
  final VoidCallback onToggleTheme;
  final bool isSettingPin;
  final VoidCallback? onPinSet;
  final VoidCallback? onUnlocked;

  const LockScreen({
    super.key,
    required this.onToggleTheme,
    this.isSettingPin = false,
    this.onPinSet,
    this.onUnlocked,
  });

  @override
  State<LockScreen> createState() => _LockScreenState();
}

class _LockScreenState extends State<LockScreen> {
  String _pin = '';
  String _confirmPin = '';
  bool _confirming = false;
  String _error = '';
  int _attempts = 0;

  void _onKeyTap(String key) {
    if (_pin.length >= 6) return;
    setState(() {
      _error = '';
      _pin += key;
    });
    if (_pin.length == 6) {
      Future.delayed(const Duration(milliseconds: 100), _submit);
    }
  }

  void _onBackspace() {
    if (_pin.isEmpty) return;
    setState(() => _pin = _pin.substring(0, _pin.length - 1));
  }

  Future<void> _submit() async {
    if (widget.isSettingPin) {
      if (!_confirming) {
        setState(() {
          _confirmPin = _pin;
          _pin = '';
          _confirming = true;
          _error = '';
        });
      } else {
        if (_pin == _confirmPin) {
          await StorageService.savePin(_pin);
          if (!mounted) return;
          widget.onPinSet?.call();
        } else {
          setState(() {
            _pin = '';
            _confirmPin = '';
            _confirming = false;
            _error = 'PINs do not match. Try again.';
          });
        }
      }
    } else {
      final correct = await StorageService.verifyPin(_pin);
      if (!mounted) return;
      if (correct) {
        _unlock();
      } else {
        _attempts++;
        if (_attempts >= 3) {
          await StorageService.wipeAll();
          if (!mounted) return;
          Navigator.pushAndRemoveUntil(
            context,
            MaterialPageRoute(
              builder: (_) =>
                  ServersScreen(onToggleTheme: widget.onToggleTheme),
            ),
            (_) => false,
          );
          return;
        }
        setState(() {
          _pin = '';
          _error = 
            'Wrong PIN. ${3 - _attempts} attempt${3 - _attempts == 1 ? '' : 's'} left.';
        });
      }
    }
  }

  void _unlock() {
    if (widget.onUnlocked != null) {
      widget.onUnlocked!();
      return;
    }
    Navigator.pushReplacement(
      context,
      MaterialPageRoute(
        builder: (_) => ServersScreen(onToggleTheme: widget.onToggleTheme),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).primaryColor;

    final String title = widget.isSettingPin
        ? (_confirming ? 'confirm PIN' : 'set PIN')
        : 'enter PIN';

    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      body: SafeArea(
        child: Column(
          children: [
            const SizedBox(height: 60),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Container(
                  width: 7, height: 7,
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
              ],
            ),
            const SizedBox(height: 48),
            Text(title,
              style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                fontSize: 18,
                fontWeight: FontWeight.w500,
              )),
            const SizedBox(height: 8),
            Text(
              _error.isNotEmpty
                  ? _error
                  : widget.isSettingPin && _confirming
                      ? 'enter PIN again to confirm'
                      : '',
              style: TextStyle(
                color: _error.isNotEmpty
                    ? const Color(0xFFf87171)
                    : Theme.of(context).textTheme.bodySmall?.color,
                fontSize: 11,
              ),
            ),
            const SizedBox(height: 32),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: List.generate(6, (i) {
                final filled = i < _pin.length;
                return Container(
                  margin: const EdgeInsets.symmetric(horizontal: 8),
                  width: 14, height: 14,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: filled ? primary : Colors.transparent,
                    border: Border.all(
                      color: filled
                          ? primary
                          : primary.withOpacity(0.3),
                      width: 1.5,
                    ),
                  ),
                );
              }),
            ),
            const SizedBox(height: 48),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 48),
              child: Column(
                children: [
                  _buildPadRow(['1', '2', '3'], primary),
                  const SizedBox(height: 12),
                  _buildPadRow(['4', '5', '6'], primary),
                  const SizedBox(height: 12),
                  _buildPadRow(['7', '8', '9'], primary),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      const Expanded(child: SizedBox(height: 60)),
                      Expanded(child: _buildPadKey('0', primary)),
                      Expanded(
                        child: GestureDetector(
                          onTap: _onBackspace,
                          child: SizedBox(
                            height: 60,
                            child: Icon(Icons.backspace_outlined,
                              size: 20,
                              color: primary.withOpacity(0.6)),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const Spacer(),
            if (widget.isSettingPin)
              GestureDetector(
                onTap: () => Navigator.pop(context),
                child: Text('cancel',
                  style: Theme.of(context).textTheme.bodySmall),
              ),
            const SizedBox(height: 24),
          ],
        ),
      ),
    );
  }

  Widget _buildPadRow(List<String> keys, Color primary) {
    return Row(
      children: keys
          .map((k) => Expanded(child: _buildPadKey(k, primary)))
          .toList(),
    );
  }

  Widget _buildPadKey(String key, Color primary) {
    return GestureDetector(
      onTap: () => _onKeyTap(key),
      child: Container(
        height: 60,
        margin: const EdgeInsets.symmetric(horizontal: 6),
        decoration: BoxDecoration(
          color: primary.withOpacity(0.08),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: primary.withOpacity(0.15),
            width: 0.5,
          ),
        ),
        child: Center(
          child: Text(key,
            style: TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.w500,
              color: Theme.of(context).textTheme.bodyLarge?.color,
            )),
        ),
      ),
    );
  }
}