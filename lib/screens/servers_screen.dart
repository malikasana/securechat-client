import 'dart:async';
import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/server.dart';
import '../services/storage_service.dart';
import '../services/background_service_manager.dart';
import 'home_screen.dart';
import 'waiting_screen.dart';
import 'add_server_screen.dart';
import 'settings_screen.dart';

// Same key used everywhere
const String _kIncomingJoinRequests = 'incoming_join_requests';

class ServersScreen extends StatefulWidget {
  final VoidCallback onToggleTheme;

  const ServersScreen({super.key, required this.onToggleTheme});

  @override
  State<ServersScreen> createState() => _ServersScreenState();
}

class _ServersScreenState extends State<ServersScreen>
    with WidgetsBindingObserver {
  List<Server> _servers = [];
  Map<String, String> _pendingRequestIds = {};
  // Per server — count of pending join requests waiting for founder approval
  Map<String, int> _joinRequestCounts = {};
  bool _loading = true;

  Timer? _pollTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _load();
    // Poll every 5 s: checks join request status for joiners AND badge counts
    // for founders.  Reading SharedPreferences is cheap.
    _pollTimer = Timer.periodic(const Duration(seconds: 5), (_) => _load());

    // Live notification from background isolate while app is foregrounded on
    // this screen.  The request is already persisted in SharedPreferences by
    // the isolate, so we just bump the badge count in the UI immediately.
    BackgroundServiceManager.instance.onJoinRequest = (serverId, payload) {
      debugPrint('[SERVERS] live join request for $serverId');
      _refreshJoinRequestCounts();
    };
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    BackgroundServiceManager.instance.onJoinRequest = null;
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _load();
    }
  }

  // ── Read badge counts straight from SharedPreferences ──
  // Same key written by background_message_service and websocket_service.
  // No draining — just peeking. Expired requests are skipped.
  Future<void> _refreshJoinRequestCounts() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw   = prefs.getString(_kIncomingJoinRequests);
      if (raw == null) {
        if (mounted) setState(() => _joinRequestCounts = {});
        return;
      }

      final now = DateTime.now().millisecondsSinceEpoch;
      final map  = Map<String, dynamic>.from(jsonDecode(raw));
      final counts = <String, int>{};

      for (final serverId in map.keys) {
        final list = (map[serverId] as List<dynamic>? ?? [])
            .map((e) => Map<String, dynamic>.from(e))
            .where((r) {
              // Only count non-expired requests (server lifetime = 48 h)
              final expiresAt = r['expires_at'] as int? ?? 0;
              return expiresAt == 0 || expiresAt > now;
            })
            .toList();
        if (list.isNotEmpty) counts[serverId] = list.length;
      }

      if (mounted) setState(() => _joinRequestCounts = counts);
    } catch (e) {
      debugPrint('[SERVERS] refreshJoinRequestCounts error: $e');
    }
  }

  Future<void> _load() async {
    final servers = await StorageService.getServers();
    final Map<String, String> pending = {};

    for (final server in servers) {
      final requestId = await StorageService.getPendingRequest(server.id);
      if (requestId != null) {
        try {
          final res = await http.get(
            Uri.parse('${server.url}/api/join-request/$requestId'),
          ).timeout(const Duration(seconds: 5));
          if (res.statusCode == 200) {
            final body = jsonDecode(res.body);
            if (body['status'] == 'approved') {
              await StorageService.removePendingRequest(server.id);
            } else if (body['status'] == 'rejected' ||
                body['status'] == 'expired') {
              await StorageService.removePendingRequest(server.id);
              await StorageService.removeServer(server.id);
            } else {
              pending[server.id] = requestId;
            }
          } else {
            pending[server.id] = requestId;
          }
        } catch (_) {
          pending[server.id] = requestId;
        }
      }
    }

    final freshServers = await StorageService.getServers();

    if (mounted) {
      setState(() {
        _servers = freshServers;
        _pendingRequestIds = pending;
        _loading = false;
      });
    }

    // Always refresh badge counts after loading servers
    await _refreshJoinRequestCounts();
  }

  Future<void> _openServer(Server server) async {
    // Clear join request badge for this server when opening HomeScreen —
    // HomeScreen._loadPersistedRequests() will pick them up and display them
    // in the approval UI.
    if (mounted) {
      setState(() => _joinRequestCounts.remove(server.id));
    }

    final requestId = _pendingRequestIds[server.id];
    if (requestId != null) {
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => WaitingScreen(
            server: server,
            requestId: requestId,
            onToggleTheme: widget.onToggleTheme,
          ),
        ),
      );
    } else {
      await StorageService.setActiveServerId(server.id);
      if (!mounted) return;
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => HomeScreen(
            server: server,
            onToggleTheme: widget.onToggleTheme,
          ),
        ),
      );
    }
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).primaryColor;
    final isDark  = Theme.of(context).brightness == Brightness.dark;

    return Scaffold(
      body: Column(
        children: [
          Container(
            padding: const EdgeInsets.fromLTRB(16, 52, 16, 12),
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
                    fontSize: 13,
                    color: primary,
                    letterSpacing: 2,
                    fontWeight: FontWeight.w500,
                  )),
                const Spacer(),
                GestureDetector(
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => SettingsScreen(
                        onToggleTheme: widget.onToggleTheme,
                      ),
                    ),
                  ),
                  child: Icon(
                    Icons.settings_outlined,
                    size: 20,
                    color: Theme.of(context).textTheme.bodySmall?.color,
                  ),
                ),
              ],
            ),
          ),

          Expanded(
            child: _loading
                ? const Center(
                    child: CircularProgressIndicator(strokeWidth: 1.5))
                : _servers.isEmpty
                    ? _buildEmpty(primary)
                    : ListView.builder(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        itemCount: _servers.length,
                        itemBuilder: (context, index) =>
                            _buildServerTile(
                                _servers[index], primary, isDark),
                      ),
          ),
        ],
      ),

      floatingActionButton: FloatingActionButton(
        onPressed: () async {
          await Navigator.push(
            context,
            MaterialPageRoute(
              builder: (_) => AddServerScreen(
                onToggleTheme: widget.onToggleTheme,
              ),
            ),
          );
          _load();
        },
        backgroundColor: primary.withOpacity(0.15),
        elevation: 0,
        child: Icon(Icons.add, color: primary),
      ),
    );
  }

  Widget _buildEmpty(Color primary) {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Container(
            width: 60, height: 60,
            decoration: BoxDecoration(
              color: primary.withOpacity(0.08),
              shape: BoxShape.circle,
              border: Border.all(
                color: primary.withOpacity(0.2),
                width: 0.5,
              ),
            ),
            child: Icon(
              Icons.lock_outline,
              color: primary.withOpacity(0.6),
              size: 24,
            ),
          ),
          const SizedBox(height: 16),
          Text('no servers yet',
            style: Theme.of(context).textTheme.bodyMedium),
          const SizedBox(height: 8),
          Text('tap + to add one',
            style: Theme.of(context).textTheme.bodySmall),
        ],
      ),
    );
  }

  Widget _buildServerTile(Server server, Color primary, bool isDark) {
    final isPending  = _pendingRequestIds.containsKey(server.id);
    final joinCount  = _joinRequestCounts[server.id] ?? 0;

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () => _openServer(server),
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
                width: 44, height: 44,
                decoration: BoxDecoration(
                  color: primary.withOpacity(0.1),
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: primary.withOpacity(0.2),
                    width: 0.5,
                  ),
                ),
                child: Center(
                  child: Text(
                    server.name
                        .substring(
                            0,
                            server.name.length >= 2
                                ? 2
                                : server.name.length)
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
                    Text(server.name,
                      style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                        fontSize: 14,
                        fontWeight: FontWeight.w500,
                      )),
                    const SizedBox(height: 2),
                    Text(
                      isPending
                          ? 'pending approval...'
                          : server.isFounder
                              ? 'founder'
                              : 'member',
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        fontSize: 11,
                        color: isPending
                            ? primary.withOpacity(0.6)
                            : null,
                      )),
                  ],
                ),
              ),
              // Red badge showing pending join request count for founders
              if (joinCount > 0)
                Container(
                  margin: const EdgeInsets.only(right: 6),
                  padding: const EdgeInsets.symmetric(
                      horizontal: 7, vertical: 3),
                  decoration: BoxDecoration(
                    color: const Color(0xFFf87171),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    '$joinCount',
                    style: const TextStyle(
                      fontSize: 10,
                      color: Colors.white,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              isPending
                  ? Icon(Icons.access_time,
                      size: 16, color: primary.withOpacity(0.5))
                  : Icon(Icons.chevron_right,
                      size: 18,
                      color: Theme.of(context)
                          .textTheme
                          .bodySmall
                          ?.color),
            ],
          ),
        ),
      ),
    );
  }
}