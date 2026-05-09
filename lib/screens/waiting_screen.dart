import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'dart:convert';
import '../models/server.dart';
import '../services/storage_service.dart';
import 'home_screen.dart';
import 'servers_screen.dart';

class WaitingScreen extends StatefulWidget {
  final Server server;
  final String requestId;
  final VoidCallback onToggleTheme;

  const WaitingScreen({
    super.key,
    required this.server,
    required this.requestId,
    required this.onToggleTheme,
  });

  @override
  State<WaitingScreen> createState() => _WaitingScreenState();
}

class _WaitingScreenState extends State<WaitingScreen> {
  Timer? _pollTimer;
  String _status = 'pending';
  String _message = 'Waiting for approval from all members...';
  int _dots = 0;
  Timer? _dotsTimer;

  @override
  void initState() {
    super.initState();
    debugPrint('[WAITING] init: requestId=${widget.requestId}');
    debugPrint('[WAITING] server id: ${widget.server.id}');
    _savePendingServer();
    _startPolling();
    _startDots();
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    _dotsTimer?.cancel();
    super.dispose();
  }

  Future<void> _savePendingServer() async {
    debugPrint('[WAITING] saving pending server to storage');
    final existing = await StorageService.getServerById(widget.server.id);
    if (existing == null) {
      await StorageService.addServer(widget.server);
      debugPrint('[WAITING] pending server saved');
    } else {
      debugPrint('[WAITING] pending server already exists');
    }
    await StorageService.savePendingRequest(
      serverId: widget.server.id,
      requestId: widget.requestId,
    );
    debugPrint('[WAITING] pending request ID saved');
  }

  void _startPolling() {
    _pollTimer = Timer.periodic(const Duration(seconds: 5), (_) => _poll());
    _poll();
  }

  void _startDots() {
    _dotsTimer = Timer.periodic(const Duration(milliseconds: 500), (_) {
      setState(() => _dots = (_dots + 1) % 4);
    });
  }

  Future<void> _poll() async {
    debugPrint('[WAITING] polling request status');
    try {
      final res = await http.get(
        Uri.parse(
            '${widget.server.url}/api/join-request/${widget.requestId}'),
      ).timeout(const Duration(seconds: 8));

      debugPrint('[WAITING] poll response: ${res.statusCode}');

      if (res.statusCode == 200) {
        final body = jsonDecode(res.body);
        final status = body['status'] as String;
        debugPrint('[WAITING] request status: $status');

        if (status == 'approved') {
          _pollTimer?.cancel();
          debugPrint('[WAITING] approved — navigating to home via servers');
          await StorageService.removePendingRequest(widget.server.id);
          if (!mounted) return;
          // Fix — pushAndRemoveUntil to ServersScreen so tile updates
          // ServersScreen will show server as member, user taps to enter
          Navigator.pushAndRemoveUntil(
            context,
            MaterialPageRoute(
              builder: (_) => ServersScreen(
                onToggleTheme: widget.onToggleTheme,
              ),
            ),
            (_) => false,
          );
        } else if (status == 'rejected') {
          _pollTimer?.cancel();
          debugPrint('[WAITING] rejected — removing server');
          await StorageService.removePendingRequest(widget.server.id);
          await StorageService.removeServer(widget.server.id);
          setState(() {
            _status = 'rejected';
            _message = 'Your request was rejected.';
          });
        } else if (status == 'expired') {
          _pollTimer?.cancel();
          debugPrint('[WAITING] expired — removing server');
          await StorageService.removePendingRequest(widget.server.id);
          await StorageService.removeServer(widget.server.id);
          setState(() {
            _status = 'expired';
            _message = 'Request expired. Please try again.';
          });
        }
      }
    } catch (e) {
      debugPrint('[WAITING] poll error: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).primaryColor;
    final isPending = _status == 'pending';

    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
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

              Container(
                width: 64, height: 64,
                decoration: BoxDecoration(
                  color: _status == 'rejected' || _status == 'expired'
                      ? const Color(0xFFf87171).withOpacity(0.1)
                      : primary.withOpacity(0.1),
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: _status == 'rejected' || _status == 'expired'
                        ? const Color(0xFFf87171).withOpacity(0.3)
                        : primary.withOpacity(0.3),
                    width: 0.5,
                  ),
                ),
                child: Center(
                  child: isPending
                      ? SizedBox(
                          width: 24, height: 24,
                          child: CircularProgressIndicator(
                            color: primary,
                            strokeWidth: 1.5,
                          ),
                        )
                      : Icon(
                          _status == 'approved'
                              ? Icons.check
                              : Icons.close,
                          color: _status == 'approved'
                              ? primary
                              : const Color(0xFFf87171),
                          size: 24,
                        ),
                ),
              ),
              const SizedBox(height: 24),

              Text(widget.server.name,
                style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                  fontSize: 18,
                  fontWeight: FontWeight.w500,
                )),
              const SizedBox(height: 8),

              Text(
                isPending
                    ? '$_message${'.' * _dots}'
                    : _message,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  fontSize: 13,
                  height: 1.6,
                ),
              ),

              if (isPending) ...[
                const SizedBox(height: 12),
                Text(
                  'You can close this screen safely.\nYour request stays active for 48 hours.',
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    fontSize: 10,
                    color: Theme.of(context).textTheme.bodySmall?.color
                        ?.withOpacity(0.5),
                  ),
                ),
              ],

              const SizedBox(height: 48),

              GestureDetector(
                onTap: () {
                  debugPrint('[WAITING] user closed waiting screen');
                  Navigator.pushReplacement(
                    context,
                    MaterialPageRoute(
                      builder: (_) =>
                          ServersScreen(onToggleTheme: widget.onToggleTheme),
                    ),
                  );
                },
                child: Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  decoration: BoxDecoration(
                    color: primary.withOpacity(0.08),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: primary.withOpacity(0.2),
                      width: 0.5,
                    ),
                  ),
                  child: Center(
                    child: Text(
                      isPending ? 'close for now' : 'back to servers',
                      style: TextStyle(
                        color: primary,
                        fontSize: 12,
                        letterSpacing: 1.5,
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