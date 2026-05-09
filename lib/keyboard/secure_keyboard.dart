import 'package:flutter/material.dart';
import 'dart:math';
import 'hmac_handler.dart';

class SecureKeyboard extends StatefulWidget {
  final Function(String) onTextInput;
  final Function() onBackspace;
  final Function() onEnter;
  final VoidCallback? onDismiss;

  const SecureKeyboard({
    super.key,
    required this.onTextInput,
    required this.onBackspace,
    required this.onEnter,
    this.onDismiss,
  });

  @override
  State<SecureKeyboard> createState() => _SecureKeyboardState();
}

class _SecureKeyboardState extends State<SecureKeyboard> {
  final Random _random = Random.secure();
  final HmacHandler _hmac = HmacHandler();

  bool _isNumMode = false;
  bool _isCaps = false;
  bool _isHoldingBackspace = false;

  final List<String> _letterKeys = [
    'q','w','e','r','t','y','u','i','o','p',
    'a','s','d','f','g','h','j','k','l',
    'z','x','c','v','b','n','m',
    'SPC','↵',
  ];

  final List<String> _numKeys = [
    '1','2','3','4','5','6','7','8','9','0',
    '+','-','*','/','=','%','#','@','&',
    '!','?',':',';','~','(',')','.','↵',
  ];

  late List<String> _shuffled;

  @override
  void initState() {
    super.initState();
    _shuffle();
  }

  @override
  void dispose() {
    _hmac.resetSession();
    super.dispose();
  }

  void _shuffle() {
    final source = _isNumMode ? _numKeys : _letterKeys;
    _shuffled = List.from(source)..shuffle(_random);
  }

  void _handleKey(String key) {
    String letter;
    if (key == 'SPC') {
      letter = ' ';
    } else if (key == '↵') {
      letter = '↵';
    } else {
      letter = _isCaps ? key.toUpperCase() : key;
    }

    _hmac.generateToken(letter);

    if (key == 'SPC') {
      widget.onTextInput(' ');
    } else if (key == '↵') {
      widget.onEnter();
    } else {
      widget.onTextInput(letter);
    }
  }

  void _startBackspaceHold() {
    _isHoldingBackspace = true;
    _backspaceLoop();
  }

  void _backspaceLoop() async {
    await Future.delayed(const Duration(milliseconds: 400));
    while (_isHoldingBackspace) {
      widget.onBackspace();
      await Future.delayed(const Duration(milliseconds: 80));
    }
  }

  void _stopBackspaceHold() {
    _isHoldingBackspace = false;
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      color: Colors.black.withOpacity(0.82),
      padding: const EdgeInsets.fromLTRB(6, 10, 6, 24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Top bar
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Row(children: [
                Container(
                  width: 5, height: 5,
                  decoration: const BoxDecoration(
                    color: Color(0xFF4ade80),
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 5),
                const Text('SECURE INPUT',
                  style: TextStyle(
                    fontSize: 9,
                    color: Color(0xFF4ade80),
                    letterSpacing: 1.5,
                  )),
              ]),
              GestureDetector(
                onTap: () => setState(() => _shuffle()),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: const Color(0xFF4ade80).withOpacity(0.08),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: const Color(0xFF4ade80).withOpacity(0.3),
                      width: 0.5,
                    ),
                  ),
                  child: const Text('⇄  SHUFFLE',
                    style: TextStyle(
                      fontSize: 9,
                      color: Color(0xFF4ade80),
                      letterSpacing: 1,
                    )),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),

          // All keys
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 5,
            runSpacing: 5,
            children: [
              ..._shuffled.map((k) => _buildKey(k)),
              _buildCaps(),
              _buildBackspace(),
              _buildToggle(),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildKey(String key) {
    final isAction = key == 'SPC' || key == '↵';
    final display = (!isAction && !_isNumMode)
        ? (_isCaps ? key.toUpperCase() : key)
        : key;
    return GestureDetector(
      onTap: () => _handleKey(key),
      child: Container(
        width: 33,
        height: 44,
        decoration: BoxDecoration(
          color: isAction
              ? Colors.white.withOpacity(0.12)
              : Colors.white.withOpacity(0.18),
          borderRadius: BorderRadius.circular(6),
          border: Border.all(
            color: Colors.white.withOpacity(0.1),
            width: 0.5,
          ),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withOpacity(0.5),
              blurRadius: 0,
              offset: const Offset(0, 2),
            ),
          ],
        ),
        child: Center(
          child: Text(
            display,
            style: TextStyle(
              fontSize: key == 'SPC' ? 8 : 15,
              fontWeight: FontWeight.w500,
              color: isAction
                  ? Colors.white.withOpacity(0.55)
                  : Colors.white.withOpacity(0.92),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildCaps() {
    return GestureDetector(
      onTap: () => setState(() => _isCaps = !_isCaps),
      child: Container(
        width: 50,
        height: 44,
        decoration: BoxDecoration(
          color: _isCaps
              ? const Color(0xFF4ade80).withOpacity(0.25)
              : Colors.white.withOpacity(0.08),
          borderRadius: BorderRadius.circular(6),
          border: Border.all(
            color: _isCaps
                ? const Color(0xFF4ade80).withOpacity(0.6)
                : Colors.white.withOpacity(0.1),
            width: 0.5,
          ),
        ),
        child: Center(
          child: Icon(
            Icons.arrow_upward,
            size: 16,
            color: _isCaps
                ? const Color(0xFF4ade80)
                : Colors.white.withOpacity(0.7),
          ),
        ),
      ),
    );
  }

  Widget _buildBackspace() {
    return GestureDetector(
      onTap: widget.onBackspace,
      onLongPressStart: (_) => _startBackspaceHold(),
      onLongPressEnd: (_) => _stopBackspaceHold(),
      child: Container(
        width: 50,
        height: 44,
        decoration: BoxDecoration(
          color: Colors.white.withOpacity(0.08),
          borderRadius: BorderRadius.circular(6),
          border: Border.all(
            color: Colors.white.withOpacity(0.1),
            width: 0.5,
          ),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withOpacity(0.5),
              blurRadius: 0,
              offset: const Offset(0, 2),
            ),
          ],
        ),
        child: Center(
          child: Icon(
            Icons.backspace_outlined,
            size: 16,
            color: Colors.white.withOpacity(0.7),
          ),
        ),
      ),
    );
  }

  Widget _buildToggle() {
    return GestureDetector(
      onTap: () => setState(() {
        _isNumMode = !_isNumMode;
        _shuffle();
      }),
      child: Container(
        width: 60,
        height: 44,
        decoration: BoxDecoration(
          color: Colors.white.withOpacity(0.08),
          borderRadius: BorderRadius.circular(6),
          border: Border.all(
            color: Colors.white.withOpacity(0.1),
            width: 0.5,
          ),
        ),
        child: Center(
          child: Text(
            _isNumMode ? 'ABC' : '?123',
            style: TextStyle(
              fontSize: 11,
              color: Colors.white.withOpacity(0.7),
            ),
          ),
        ),
      ),
    );
  }
}