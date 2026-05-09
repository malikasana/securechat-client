import 'package:flutter/material.dart';
import '../services/websocket_service.dart';
import '../services/storage_service.dart';

class ApprovalScreen extends StatefulWidget {
  final String serverId;
  final List<Map<String, dynamic>> requests;
  final Function(String) onApprove;
  final Function(String) onReject;

  const ApprovalScreen({
    super.key,
    required this.serverId,
    required this.requests,
    required this.onApprove,
    required this.onReject,
  });

  @override
  State<ApprovalScreen> createState() => _ApprovalScreenState();
}

class _ApprovalScreenState extends State<ApprovalScreen> {
  late List<Map<String, dynamic>> _requests;

  @override
  void initState() {
    super.initState();
    _requests = List.from(widget.requests);
  }

  Future<void> _approve(String requestId) async {
    WebSocketService.instance.sendJoinResponse(
      requestId: requestId,
      approved: true,
    );
    // Remove from persistent storage so it doesn't reappear
    await StorageService.removeIncomingRequest(
      serverId: widget.serverId,
      requestId: requestId,
    );
    setState(() =>
        _requests.removeWhere((r) => r['request_id'] == requestId));
    widget.onApprove(requestId);
    if (_requests.isEmpty) Navigator.pop(context);
  }

  Future<void> _reject(String requestId) async {
    WebSocketService.instance.sendJoinResponse(
      requestId: requestId,
      approved: false,
    );
    // Remove from persistent storage so it doesn't reappear
    await StorageService.removeIncomingRequest(
      serverId: widget.serverId,
      requestId: requestId,
    );
    setState(() =>
        _requests.removeWhere((r) => r['request_id'] == requestId));
    widget.onReject(requestId);
    if (_requests.isEmpty) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).primaryColor;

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
                Text('join requests',
                  style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                    fontSize: 15,
                    fontWeight: FontWeight.w500,
                  )),
                const Spacer(),
                Container(
                  padding: const EdgeInsets.symmetric(
                      horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: primary.withOpacity(0.1),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    '${_requests.length}',
                    style: TextStyle(
                      fontSize: 11,
                      color: primary,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ],
            ),
          ),

          Expanded(
            child: _requests.isEmpty
                ? Center(
                    child: Text('no pending requests',
                      style: Theme.of(context).textTheme.bodySmall))
                : ListView.builder(
                    padding: const EdgeInsets.all(12),
                    itemCount: _requests.length,
                    itemBuilder: (context, index) =>
                        _buildRequestCard(_requests[index], primary),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildRequestCard(
      Map<String, dynamic> request, Color primary) {
    final name = request['requester_name'] as String? ?? 'Unknown';

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: primary.withOpacity(0.05),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: primary.withOpacity(0.15),
          width: 0.5,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 40, height: 40,
                decoration: BoxDecoration(
                  color: primary.withOpacity(0.1),
                  shape: BoxShape.circle,
                ),
                child: Center(
                  child: Text(
                    name.substring(0, name.length >= 2 ? 2 : name.length)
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
                      style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                        fontSize: 14,
                        fontWeight: FontWeight.w500,
                      )),
                    Text('wants to join',
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        fontSize: 11,
                      )),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: GestureDetector(
                  onTap: () => _reject(request['request_id']),
                  child: Container(
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    decoration: BoxDecoration(
                      color: const Color(0xFFf87171).withOpacity(0.1),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                        color: const Color(0xFFf87171).withOpacity(0.3),
                        width: 0.5,
                      ),
                    ),
                    child: const Center(
                      child: Text('REJECT',
                        style: TextStyle(
                          fontSize: 10,
                          color: Color(0xFFf87171),
                          letterSpacing: 1,
                          fontWeight: FontWeight.w500,
                        )),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: GestureDetector(
                  onTap: () => _approve(request['request_id']),
                  child: Container(
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    decoration: BoxDecoration(
                      color: primary.withOpacity(0.1),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                        color: primary.withOpacity(0.3),
                        width: 0.5,
                      ),
                    ),
                    child: Center(
                      child: Text('APPROVE',
                        style: TextStyle(
                          fontSize: 10,
                          color: primary,
                          letterSpacing: 1,
                          fontWeight: FontWeight.w500,
                        )),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}