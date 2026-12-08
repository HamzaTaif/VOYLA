import 'dart:convert';
import 'package:web_socket_channel/web_socket_channel.dart';

/// Broadcasts real-time events (new orders, KDS status changes, table updates,
/// KPRA submissions, low stock alerts, sync updates) to connected Windows tills,
/// kitchen displays, waiter phones, and owner phones.
class RealtimeHub {
  final Set<WebSocketChannel> _clients = {};

  void register(WebSocketChannel channel) {
    _clients.add(channel);
    channel.stream.listen(
      (_) {},
      onDone: () => _clients.remove(channel),
      onError: (_) => _clients.remove(channel),
    );
  }

  void broadcast(String event, Map<String, dynamic> payload) {
    final encoded = jsonEncode({
      'event': event,
      'timestamp': DateTime.now().toUtc().toIso8601String(),
      'data': payload,
    });
    final stale = <WebSocketChannel>[];
    for (final client in _clients) {
      try {
        client.sink.add(encoded);
      } catch (_) {
        stale.add(client);
      }
    }
    _clients.removeAll(stale);
  }

  int get connectedCount => _clients.length;
}
