import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

class TvKeyCodes {
  static const int home = 3;
  static const int back = 4;
  static const int dpadUp = 19;
  static const int dpadDown = 20;
  static const int dpadLeft = 21;
  static const int dpadRight = 22;
  static const int dpadCenter = 23;
  static const int volumeUp = 24;
  static const int volumeDown = 25;
  static const int power = 26;
  static const int mute = 164;
  static const int channelUp = 166;
  static const int channelDown = 167;
  static const int mediaPlayPause = 85;
  static const int mediaStop = 86;
  static const int mediaRewind = 89;
  static const int mediaFastForward = 90;
  static const int tvInput = 178;
  static const int settings = 176;
  static const int assist = 219;
}

class TvRemoteClient {
  SecureSocket? _remoteSocket;
  SecureSocket? _pairingSocket;
  StreamSubscription<Uint8List>? _remoteSub;
  String? _connectedHost;

  bool get isConnected => _remoteSocket != null;
  String? get connectedHost => _connectedHost;

  /// Connects to Android TV Remote Protocol v2 control port (6466).
  /// Uses mutual TLS; self-signed TV certificates are accepted on LAN.
  Future<void> connect(String host, {int port = 6466}) async {
    await disconnect();
    _remoteSocket = await SecureSocket.connect(
      host,
      port,
      onBadCertificate: (_) => true,
      timeout: const Duration(seconds: 6),
    );
    _connectedHost = host;
    _remoteSub = _remoteSocket!.listen(
      _handleIncomingPacket,
      onError: (_) => disconnect(),
      onDone: () => disconnect(),
    );
  }

  /// Initiates Android TV Remote v2 pairing on port 6467 so the TV displays a 6-char PIN.
  Future<void> startPairing(String host, {int pairingPort = 6467}) async {
    await _pairingSocket?.close();
    _pairingSocket = await SecureSocket.connect(
      host,
      pairingPort,
      onBadCertificate: (_) => true,
      timeout: const Duration(seconds: 6),
    );
    // PairingRequest (field 10 in OuterMessage)
    final clientName = utf8.encode('TV Link Remote');
    final payload = _wrapVarintFrame([0x52, clientName.length + 2, 0x0A, clientName.length, ...clientName]);
    _pairingSocket?.add(payload);
  }

  Future<void> submitPairingPin(String hexPin) async {
    if (_pairingSocket == null) return;
    final pinBytes = utf8.encode(hexPin.trim().toUpperCase());
    final payload = _wrapVarintFrame([0xFA, 0x01, pinBytes.length, ...pinBytes]);
    _pairingSocket?.add(payload);
    await _pairingSocket?.flush();
  }

  /// Sends a RemoteKeyInject packet (Android TV Remote Protocol v2).
  Future<void> sendKey(int keyCode, {int direction = 3 /* SHORT press */}) async {
    if (_remoteSocket == null) return;
    // RemoteMessage { remote_key_inject (field 10): { key_code (field 1), direction (field 2) } }
    final inner = <int>[
      0x08, ..._encodeVarint(keyCode),
      0x10, ..._encodeVarint(direction),
    ];
    final outer = <int>[0x52, ..._encodeVarint(inner.length), ...inner];
    _remoteSocket!.add(_wrapVarintFrame(outer));
    await _remoteSocket!.flush();
  }

  /// Launches an Android TV app via deep-link URI (RemoteAppLinkLaunchRequest).
  Future<void> launchAppUri(String uri) async {
    if (_remoteSocket == null) return;
    final uriBytes = utf8.encode(uri);
    final inner = <int>[0x0A, ..._encodeVarint(uriBytes.length), ...uriBytes];
    final outer = <int>[0xAA, 0x03, ..._encodeVarint(inner.length), ...inner];
    _remoteSocket!.add(_wrapVarintFrame(outer));
    await _remoteSocket!.flush();
  }

  void _handleIncomingPacket(Uint8List data) {
    // Respond to RemotePingRequest (field 8) with RemotePingResponse (field 9)
    if (data.length >= 3 && data[1] == 0x42) {
      _remoteSocket?.add(_wrapVarintFrame([0x4A, 0x02, 0x08, 0x01]));
    }
  }

  List<int> _encodeVarint(int value) {
    final out = <int>[];
    var v = value;
    while (v >= 0x80) {
      out.add((v & 0x7F) | 0x80);
      v >>= 7;
    }
    out.add(v);
    return out;
  }

  Uint8List _wrapVarintFrame(List<int> body) {
    final len = _encodeVarint(body.length);
    return Uint8List.fromList([...len, ...body]);
  }

  Future<void> disconnect() async {
    await _remoteSub?.cancel();
    _remoteSub = null;
    await _remoteSocket?.close();
    _remoteSocket = null;
    await _pairingSocket?.close();
    _pairingSocket = null;
    _connectedHost = null;
  }
}
