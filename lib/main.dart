import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'services/tv_discovery_service.dart';
import 'services/tv_remote_client.dart';

// ignore_for_file: deprecated_member_use

void main() {
  runApp(const TvLinkApp());
}

class TvLinkApp extends StatelessWidget {
  const TvLinkApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'TV Link',
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark().copyWith(
        scaffoldBackgroundColor: const Color(0xFF090B10),
        colorScheme: const ColorScheme.dark(
          primary: Color(0xFF3B82F6),
          surface: Color(0xFF11141C),
        ),
      ),
      home: const RemoteHomePage(),
    );
  }
}

class RemoteHomePage extends StatefulWidget {
  const RemoteHomePage({super.key});

  @override
  State<RemoteHomePage> createState() => _RemoteHomePageState();
}

class _RemoteHomePageState extends State<RemoteHomePage>
    with WidgetsBindingObserver {
  final TvDiscoveryService _discovery = TvDiscoveryService();
  final TvRemoteClient _client = TvRemoteClient();
  StreamSubscription<List<DiscoveredTv>>? _scanSub;

  List<DiscoveredTv> _tvs = [];
  DiscoveredTv? _activeTv;
  bool _isScanning = false;
  bool _useTouchpad = false;
  String _statusText = 'Tap Select TV to scan Wi-Fi';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);

    // Wire up the disconnect callback so the UI reflects the real state
    _client.onDisconnected = () {
      if (mounted) {
        setState(() {
          _activeTv = null;
          _statusText = 'TV disconnected — tap Select TV to reconnect';
        });
      }
    };

    _scanSub = _discovery.devicesStream.listen((devices) {
      if (mounted) {
        setState(() {
          _tvs = devices;
          if (!_client.isConnected) {
            _statusText = devices.isEmpty
                ? 'No TVs found yet — tap Select TV'
                : 'Found ${devices.length} TV(s) on Wi-Fi';
          }
        });
      }
    });
    _startScan();
  }

  /// Called by the OS when the app comes back to the foreground (screen unlock,
  /// switching back from another app, etc.)
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _activeTv != null) {
      _reconnect();
    }
  }

  Future<void> _reconnect() async {
    if (_client.isConnected) return;
    if (mounted) setState(() => _statusText = 'Reconnecting...');
    final ok = await _client.reconnectIfNeeded();
    if (mounted) {
      setState(() {
        _statusText = ok
            ? 'Connected • ${_client.connectedHost}'
            : 'Reconnect failed — tap Select TV';
        if (!ok) _activeTv = null;
      });
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _scanSub?.cancel();
    _discovery.dispose();
    _client.disconnect();
    super.dispose();
  }

  Future<void> _startScan() async {
    setState(() {
      _isScanning = true;
      if (!_client.isConnected) _statusText = 'Scanning Wi-Fi for Android TVs...';
    });
    try {
      await _discovery.startScan();
    } catch (e) {
      if (mounted) {
        setState(() => _statusText = 'Scan finished — enter IP if needed');
      }
    } finally {
      if (mounted) setState(() => _isScanning = false);
    }
  }

  Future<void> _connectToTv(DiscoveredTv tv) async {
    setState(() => _statusText = 'Connecting to ${tv.host}...');
    try {
      await _client.connect(tv.host, port: tv.port);
      if (mounted) {
        setState(() {
          _activeTv = tv;
          _statusText = 'Connected • ${tv.host}';
        });
      }
    } catch (_) {
      // Not paired yet — start v2 pairing on port 6467
      setState(() => _statusText = 'Starting pairing with ${tv.host}...');
      try {
        await _client.startPairing(tv.host);
        if (mounted) {
          setState(() => _statusText = 'Check TV screen for 6-digit PIN');
          _showPairingDialog(tv);
        }
      } catch (e) {
        if (mounted) {
          setState(() => _statusText = 'Could not reach ${tv.host} (check Wi-Fi)');
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Connection failed: $e')),
          );
        }
      }
    }
  }

  Future<void> _sendKey(int keyCode) async {
    HapticFeedback.lightImpact();
    if (!_client.isConnected) {
      // Try a quick reconnect before giving up
      if (_activeTv != null) {
        await _reconnect();
        if (!_client.isConnected) return;
      } else {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Connect to a TV on your Wi-Fi first')),
          );
        }
        return;
      }
    }
    await _client.sendKey(keyCode);
  }

  void _showPairingDialog(DiscoveredTv tv) {
    final pinController = TextEditingController();
    bool submitting = false;
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          backgroundColor: const Color(0xFF141822),
          title: Text('Pair with ${tv.name}'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                'Enter the 6-character code shown on your TV screen:',
                style: TextStyle(fontSize: 13, color: Colors.white70),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: pinController,
                maxLength: 6,
                textCapitalization: TextCapitalization.characters,
                decoration: const InputDecoration(
                  hintText: 'e.g. A1B2C3',
                  border: OutlineInputBorder(),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: submitting ? null : () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            ElevatedButton(
              onPressed: submitting
                  ? null
                  : () async {
                      setDialogState(() => submitting = true);
                      final ok = await _client.submitPairingPin(pinController.text);
                      if (ok) {
                        await _client.connect(tv.host, port: tv.port);
                        if (mounted) {
                          setState(() {
                            _activeTv = tv;
                            _statusText = 'Paired & Connected • ${tv.host}';
                          });
                          Navigator.pop(ctx);
                        }
                      } else {
                        setDialogState(() => submitting = false);
                        if (mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(content: Text('Invalid PIN or pairing timed out. Try again.')),
                          );
                        }
                      }
                    },
              child: Text(submitting ? 'Pairing...' : 'Pair'),
            ),
          ],
        ),
      ),
    );
  }

  void _showDeviceSheet() {
    final ipController = TextEditingController();
    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF141822),
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => Padding(
        padding: EdgeInsets.fromLTRB(
          20,
          20,
          20,
          MediaQuery.of(ctx).viewInsets.bottom + 24,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text(
                  'Android TVs on Same Wi-Fi',
                  style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
                ),
                IconButton(
                  onPressed: _isScanning ? null : _startScan,
                  icon: _isScanning
                      ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.refresh),
                ),
              ],
            ),
            const SizedBox(height: 8),
            if (_tvs.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 16),
                child: Text(
                  'Scanning Wi-Fi & local subnet (port 6466)... You can also enter your TV IP below.',
                  style: TextStyle(color: Colors.white60, fontSize: 13),
                ),
              )
            else
              ..._tvs.map((tv) => ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.tv, color: Color(0xFF3B82F6)),
                    title: Text(tv.name),
                    subtitle: Text('${tv.host}:${tv.port}'),
                    trailing: ElevatedButton(
                      onPressed: () {
                        Navigator.pop(ctx);
                        _connectToTv(tv);
                      },
                      child: const Text('Connect'),
                    ),
                  )),
            const Divider(height: 24),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: ipController,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      hintText: 'Manual TV IP (e.g. 192.168.1.5)',
                      isDense: true,
                      border: OutlineInputBorder(),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                ElevatedButton(
                  onPressed: () {
                    final ip = ipController.text.trim();
                    if (ip.isEmpty) return;
                    Navigator.pop(ctx);
                    _connectToTv(DiscoveredTv(name: 'Android TV ($ip)', host: ip));
                  },
                  child: const Text('Pair'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _roundBtn(IconData icon, int keyCode, {Color? color}) {
    return InkWell(
      onTap: () => _sendKey(keyCode),
      borderRadius: BorderRadius.circular(28),
      child: Container(
        width: 52,
        height: 52,
        decoration: BoxDecoration(
          color: const Color(0xFF1B1F2A),
          shape: BoxShape.circle,
          border: Border.all(color: Colors.white12),
        ),
        child: Icon(icon, color: color ?? Colors.white, size: 22),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        backgroundColor: const Color(0xFF090B10),
        elevation: 0,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('TV Link', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
            Text(_statusText, style: const TextStyle(fontSize: 11, color: Colors.white60)),
          ],
        ),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: ActionChip(
              avatar: Icon(
                Icons.wifi,
                size: 16,
                color: _client.isConnected ? Colors.greenAccent : Colors.blueAccent,
              ),
              label: Text(_activeTv?.name ?? 'Select TV'),
              onPressed: _showDeviceSheet,
            ),
          ),
        ],
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
          child: Column(
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  _roundBtn(Icons.power_settings_new, TvKeyCodes.power, color: Colors.redAccent),
                  _roundBtn(Icons.input, TvKeyCodes.tvInput),
                  _roundBtn(Icons.settings, TvKeyCodes.settings),
                ],
              ),
              const SizedBox(height: 20),
              SegmentedButton<bool>(
                segments: const [
                  ButtonSegment(value: false, label: Text('D-Pad')),
                  ButtonSegment(value: true, label: Text('Touchpad')),
                ],
                selected: {_useTouchpad},
                onSelectionChanged: (s) => setState(() => _useTouchpad = s.first),
              ),
              const SizedBox(height: 20),
              if (!_useTouchpad)
                Container(
                  width: 230,
                  height: 230,
                  decoration: BoxDecoration(
                    color: const Color(0xFF181C26),
                    shape: BoxShape.circle,
                    border: Border.all(color: Colors.white12),
                  ),
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      Positioned(
                        top: 8,
                        child: IconButton(
                          icon: const Icon(Icons.keyboard_arrow_up, size: 34),
                          onPressed: () => _sendKey(TvKeyCodes.dpadUp),
                        ),
                      ),
                      Positioned(
                        bottom: 8,
                        child: IconButton(
                          icon: const Icon(Icons.keyboard_arrow_down, size: 34),
                          onPressed: () => _sendKey(TvKeyCodes.dpadDown),
                        ),
                      ),
                      Positioned(
                        left: 8,
                        child: IconButton(
                          icon: const Icon(Icons.keyboard_arrow_left, size: 34),
                          onPressed: () => _sendKey(TvKeyCodes.dpadLeft),
                        ),
                      ),
                      Positioned(
                        right: 8,
                        child: IconButton(
                          icon: const Icon(Icons.keyboard_arrow_right, size: 34),
                          onPressed: () => _sendKey(TvKeyCodes.dpadRight),
                        ),
                      ),
                      ElevatedButton(
                        style: ElevatedButton.styleFrom(
                          shape: const CircleBorder(),
                          fixedSize: const Size(82, 82),
                          backgroundColor: const Color(0xFF262C3B),
                        ),
                        onPressed: () => _sendKey(TvKeyCodes.dpadCenter),
                        child: const Text('OK', style: TextStyle(fontWeight: FontWeight.bold)),
                      ),
                    ],
                  ),
                )
              else
                GestureDetector(
                  onTap: () => _sendKey(TvKeyCodes.dpadCenter),
                  onHorizontalDragEnd: (details) {
                    final v = details.primaryVelocity ?? 0;
                    if (v > 0) _sendKey(TvKeyCodes.dpadRight);
                    if (v < 0) _sendKey(TvKeyCodes.dpadLeft);
                  },
                  onVerticalDragEnd: (details) {
                    final v = details.primaryVelocity ?? 0;
                    if (v > 0) _sendKey(TvKeyCodes.dpadDown);
                    if (v < 0) _sendKey(TvKeyCodes.dpadUp);
                  },
                  child: Container(
                    width: double.infinity,
                    height: 230,
                    decoration: BoxDecoration(
                      color: const Color(0xFF141A26),
                      borderRadius: BorderRadius.circular(24),
                      border: Border.all(color: Colors.blueAccent.withOpacity(0.3)),
                    ),
                    child: const Center(
                      child: Text(
                        'Swipe to navigate • Tap for OK',
                        style: TextStyle(color: Colors.white60),
                      ),
                    ),
                  ),
                ),
              const SizedBox(height: 24),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  _roundBtn(Icons.arrow_back, TvKeyCodes.back),
                  _roundBtn(Icons.home, TvKeyCodes.home),
                  _roundBtn(Icons.mic, TvKeyCodes.assist, color: Colors.blueAccent),
                ],
              ),
              const SizedBox(height: 20),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  _roundBtn(Icons.volume_down, TvKeyCodes.volumeDown),
                  _roundBtn(Icons.volume_off, TvKeyCodes.mute),
                  _roundBtn(Icons.volume_up, TvKeyCodes.volumeUp),
                  _roundBtn(Icons.play_arrow, TvKeyCodes.mediaPlayPause),
                ],
              ),
              const SizedBox(height: 24),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                alignment: WrapAlignment.center,
                children: [
                  ActionChip(
                    avatar: const Icon(Icons.play_circle_outline, size: 18),
                    label: const Text('YouTube'),
                    onPressed: () => _client.launchAppUri('vnd.youtube://'),
                  ),
                  ActionChip(
                    avatar: const Icon(Icons.movie_outlined, size: 18),
                    label: const Text('Netflix'),
                    onPressed: () => _client.launchAppUri('nflx://www.netflix.com/'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
