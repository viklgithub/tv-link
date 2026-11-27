import 'dart:async';
import 'package:nsd/nsd.dart';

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
  static const String serviceType = '_androidtvremote2._tcp';
  Discovery? _discovery;
  final _controller = StreamController<List<DiscoveredTv>>.broadcast();
  final Map<String, DiscoveredTv> _found = {};

  Stream<List<DiscoveredTv>> get devicesStream => _controller.stream;
  List<DiscoveredTv> get currentDevices => _found.values.toList();

  Future<void> startScan() async {
    await stopScan();
    _found.clear();
    _controller.add([]);

    _discovery = await startDiscovery(
      serviceType,
      ipLookupType: IpLookupType.any,
    );

    _discovery?.addServiceListener((service, status) {
      final host = service.host ??
          (service.addresses != null && service.addresses!.isNotEmpty
              ? service.addresses!.first.address
              : null);
      if (host == null) return;

      final tv = DiscoveredTv(
        name: service.name ?? 'Android TV ($host)',
        host: host,
        port: service.port ?? 6466,
      );

      if (status == ServiceStatus.found) {
        _found[host] = tv;
      } else {
        _found.remove(host);
      }
      _controller.add(_found.values.toList());
    });
  }

  Future<void> stopScan() async {
    if (_discovery != null) {
      await stopDiscovery(_discovery!);
      _discovery = null;
    }
  }

  void dispose() {
    stopScan();
    _controller.close();
  }
}
