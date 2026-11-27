import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'services/tv_discovery_service.dart';
import 'services/tv_remote_client.dart';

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

class _RemoteHomePageState extends State<RemoteHomePage> {
  final TvDiscoveryService _discovery = TvDiscoveryService();
  final TvRemoteClient _client = TvRemoteClient();
  StreamSubscription<List<DiscoveredTv>>? _scanSub;

  List<DiscoveredTv> _tvs = [];
  DiscoveredTv? _activeTv;
  bool _isScanning = false;
  bool _useTouchpad = false;
  String _statusText = 'Not connected — tap Select TV';

  @override
  void initState() {
    super.initState();
    _scanSub = _discovery.devicesStream.listen((devices) {
      setState(() => _tvs = devices);
    });
    _startScan();
  }

  @override
  void dispose() {
    _scanSub?.cancel();
    _discovery.dispose();
    _client.disconnect();
    super.dispose();
  }

  Future<void> _startScan() async {
    setState(() => _isScanning = true);
    try {
      await _discovery.startScan();
    } catch (e) {
      if (mounted) {
        setState(() => _statusText = 'Wi-Fi scan error: $e');
      }
    } finally {
      if (mounted) setState(() => _isScanning = false);
    }
  }

  Future<void> _connectToTv(DiscoveredTv tv) async {
    setState(() => _statusText = 'Connecting to ${tv.name}...');
    try {
      await _client.connect(tv.host, port: tv.port);
      setState(() {
        _activeTv = tv;
        _statusText = 'Connected • ${tv.host}';
      });
    } catch (_) {
      // If pairing is needed first, initiate pairing flow
      await _client.startPairing(tv.host);
      if (mounted) _showPairingDialog(tv);
    }
  }

  Future<void> _sendKey(int keyCode) async {
    HapticFeedback.lightImpact();
    if (!_client.isConnected) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Connect to a TV on your Wi-Fi first')),
      );
      return;
    }
    await _client.sendKey(keyCode);
  }

  void _showPairingDialog(DiscoveredTv tv) {
    final pinController = TextEditingController();
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF141822),
        title: Text('Pair with ${tv.name}'),
        content: TextField(
          controller: pinController,
          maxLength: 6,
          textCapitalization: TextCapitalization.characters,
          decoration: const InputDecoration(
            hintText: 'Enter 6-char PIN on TV screen',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () async {
              await _client.submitPairingPin(pinController.text);
              await _client.connect(tv.host, port: tv.port);
              if (mounted) {
                setState(() {
                  _activeTv = tv;
                  _statusText = 'Paired & Connected • ${tv.host}';
                });
                Navigator.pop(ctx);
              }
            },
            child: const Text('Pair'),
          ),
        ],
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
                  icon: const Icon(Icons.refresh),
                ),
              ],
            ),
            const SizedBox(height: 8),
            if (_tvs.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 16),
                child: Text(
                  'Scanning _androidtvremote2._tcp on your Wi-Fi... You can also enter your TV IP below.',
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
                      hintText: 'Manual TV IP (e.g. 192.168.1.42)',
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
              // Top Row: Power, Input, Settings
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  _roundBtn(Icons.power_settings_new, TvKeyCodes.power, color: Colors.redAccent),
                  _roundBtn(Icons.input, TvKeyCodes.tvInput),
                  _roundBtn(Icons.settings, TvKeyCodes.settings),
                ],
              ),
              const SizedBox(height: 20),

              // D-Pad / Touchpad Mode Switch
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

              // Back, Home, Voice
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  _roundBtn(Icons.arrow_back, TvKeyCodes.back),
                  _roundBtn(Icons.home, TvKeyCodes.home),
                  _roundBtn(Icons.mic, TvKeyCodes.assist, color: Colors.blueAccent),
                ],
              ),
              const SizedBox(height: 20),

              // Volume & Playback Row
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

              // Quick Launch Apps
              Wrap(
                spacing: 10,
                runSpacing: 10,
                alignment: WrapAlignment.center,
                children: [
                  ActionChip(
                    label: const Text('YouTube'),
                    onPressed: () => _client.launchAppUri('https://www.youtube.com'),
                  ),
                  ActionChip(
                    label: const Text('Netflix'),
                    onPressed: () => _client.launchAppUri('https://www.netflix.com'),
                  ),
                  ActionChip(
                    label: const Text('Prime Video'),
                    onPressed: () => _client.launchAppUri('https://app.primevideo.com'),
                  ),
                  ActionChip(
                    label: const Text('Spotify'),
                    onPressed: () => _client.launchAppUri('spotify:'),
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
