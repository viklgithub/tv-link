import 'dart:async';
import 'dart:io';
import 'package:multicast_dns/multicast_dns.dart';

class DiscoveredTv {
  final String name;
  final String host;
  final int port;

  const DiscoveredTv({
    required this.name,
    required this.host,
    this.port = 6466,
  });

  @override
  bool operator ==(Object other) =>
      other is DiscoveredTv && other.host == host && other.port == port;

  @override
  int get hashCode => Object.hash(host, port);
}

class TvDiscoveryService {
  static const String _serviceType = '_androidtvremote2._tcp.local';
  final _controller = StreamController<List<DiscoveredTv>>.broadcast();
  final Map<String, DiscoveredTv> _found = {};
  bool _scanning = false;

  Stream<List<DiscoveredTv>> get devicesStream => _controller.stream;
  List<DiscoveredTv> get currentDevices => _found.values.toList();

  Future<void> startScan() async {
    if (_scanning) return;
    _scanning = true;
    _found.clear();
    _controller.add([]);

    try {
      await Future.wait([
        _scanMdns(),
        _scanLocalSubnet(),
      ]);
    } finally {
      _scanning = false;
    }
  }

  Future<void> _scanMdns() async {
    MDnsClient? client;
    try {
      client = MDnsClient(
        rawDatagramSocketFactory: (
          dynamic host,
          int port, {
          bool? reuseAddress,
          bool? reusePort,
          int? ttl,
        }) {
          return RawDatagramSocket.bind(
            host,
            port,
            reuseAddress: true,
            reusePort: !Platform.isAndroid && (reusePort ?? false),
            ttl: ttl ?? 255,
          );
        },
      );
      await client.start();

      await for (final ptr in client
          .lookup<PtrResourceRecord>(ResourceRecordQuery.serverPointer(_serviceType))
          .timeout(const Duration(seconds: 4), onTimeout: (sink) => sink.close())) {
        await for (final srv in client
            .lookup<SrvResourceRecord>(ResourceRecordQuery.service(ptr.domainName))
            .timeout(const Duration(seconds: 2), onTimeout: (sink) => sink.close())) {
          await for (final ip in client
              .lookup<IPAddressResourceRecord>(ResourceRecordQuery.addressIPv4(srv.target))
              .timeout(const Duration(seconds: 2), onTimeout: (sink) => sink.close())) {
            final host = ip.address.address;
            final cleanName = ptr.domainName
                .replaceAll('._androidtvremote2._tcp.local', '')
                .replaceAll('.local', '');
            _addDevice(DiscoveredTv(
              name: cleanName.isNotEmpty ? cleanName : 'Android TV ($host)',
              host: host,
              port: srv.port,
            ));
          }
        }
      }
    } catch (_) {
      // Fallback subnet scan will still find TVs on port 6466
    } finally {
      client?.stop();
    }
  }

  Future<void> _scanLocalSubnet() async {
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      String? localIp;
      for (final iface in interfaces) {
        for (final addr in iface.addresses) {
          if (addr.address.startsWith('192.168.') ||
              addr.address.startsWith('10.') ||
              addr.address.startsWith('172.')) {
            localIp = addr.address;
            break;
          }
        }
        if (localIp != null) break;
      }
      if (localIp == null) return;

      final parts = localIp.split('.');
      if (parts.length != 4) return;
      final prefix = '${parts[0]}.${parts[1]}.${parts[2]}';

      // Probe port 6466 across the /24 subnet in batches of 32
      for (int start = 1; start <= 254; start += 32) {
        final futures = <Future<void>>[];
        for (int i = start; i < start + 32 && i <= 254; i++) {
          final ip = '$prefix.$i';
          if (ip == localIp) continue;
          futures.add(_probePort(ip, 6466));
        }
        await Future.wait(futures);
      }
    } catch (_) {}
  }

  Future<void> _probePort(String ip, int port) async {
    try {
      final socket = await Socket.connect(
        ip,
        port,
        timeout: const Duration(milliseconds: 450),
      );
      socket.destroy();
      _addDevice(DiscoveredTv(name: 'Android TV ($ip)', host: ip, port: port));
    } catch (_) {}
  }

  void _addDevice(DiscoveredTv tv) {
    if (!_found.containsKey(tv.host)) {
      _found[tv.host] = tv;
      _controller.add(_found.values.toList());
    }
  }

  Future<void> stopScan() async {
    _scanning = false;
  }

  void dispose() {
    _controller.close();
  }
}
