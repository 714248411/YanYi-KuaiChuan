import 'dart:async';
import 'dart:io';

import 'package:mdns_dart/mdns_dart.dart' as mdns;

/// Publish only the address of this installation; invitations stay in the URL fragment.
class _HostZone implements mdns.Zone {
  final String host;
  final String address;
  _HostZone(this.host, this.address);

  @override
  List<mdns.DNSResourceRecord> records(mdns.DNSQuestion question) {
    final queried = question.name.toLowerCase().replaceFirst(RegExp(r'\.$'), '');
    if (queried != host || (question.type != mdns.DNSType.A && question.type != mdns.DNSType.ANY)) return [];
    return [mdns.ARecord(name: '$host.', address: address, dnsClass: mdns.DNSClass.IN | 0x8000, ttl: 10)];
  }
}

class NetworkName {
  final String host;
  final void Function() changed;
  NetworkName(this.host, this.changed);
  mdns.MDNSServer? _server;
  String? _binding;
  bool _refreshing = false;
  List<String> preferred = [];
  bool get active => _server != null;
  Future<void> refresh() async {
    if (_refreshing) return;
    _refreshing = true;
    try {
      final nets = await NetworkInterface.list(type: InternetAddressType.IPv4);
      final candidates = [
        for (final net in nets)
          for (final ip in net.addresses)
            if (!ip.isLoopback && !ip.isLinkLocal) (net, ip.address),
      ];
      candidates.sort((a, b) {
        int score(String ip) {
          final index = preferred.indexOf(ip);
          return index < 0 ? 1000 : index;
        }

        return score(a.$2).compareTo(score(b.$2));
      });
      final candidate = candidates.firstOrNull;
      final next = candidate == null ? null : '${candidate.$1.index}:${candidate.$2}';
      if (next == _binding && (next == null || active)) return;
      final old = _server;
      _server = null;
      _binding = null;
      if (old != null) await old.stop();
      if (candidate != null) {
        var listening = false;
        final server = mdns.MDNSServer(
          mdns.MDNSServerConfig(
            zone: _HostZone(host, candidate.$2),
            networkInterface: candidate.$1,
            multicastHops: 255,
            logger: (message) {
              if (message.contains('IPv4 multicast socket bound')) listening = true;
            },
          ),
        );
        await server.start();
        if (!listening) {
          await server.stop();
          changed();
          return;
        }
        _server = server;
        _binding = next;
      }
      changed();
    } on SocketException {
      // Direct IP access stays available when the LAN blocks multicast.
    } on StateError {
      // Retry on the next interface refresh.
    } finally {
      _refreshing = false;
    }
  }
}
