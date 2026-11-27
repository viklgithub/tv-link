import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:basic_utils/basic_utils.dart';
import 'package:crypto/crypto.dart';
import 'package:shared_preferences/shared_preferences.dart';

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
  static const _prefCertKey = 'tv_link_client_cert_pem';
  static const _prefPrivKey = 'tv_link_client_priv_pem';

  SecureSocket? _remoteSocket;
  SecureSocket? _pairingSocket;
  StreamSubscription<Uint8List>? _remoteSub;
  StreamSubscription<Uint8List>? _pairingSub;

  String? _clientCertPem;
  String? _clientKeyPem;
  X509Certificate? _serverCert;
  String? _connectedHost;
  int _connectedPort = 6466;

  final List<int> _pairingBuffer = [];
  Completer<void>? _pairingAckCompleter;
  Completer<void>? _pairingOptionCompleter;
  Completer<void>? _pairingConfigCompleter;
  Completer<bool>? _pairingSecretCompleter;

  // Keepalive ping timer – TV drops idle connections after ~20s
  Timer? _pingTimer;

  // Called whenever the connection is lost (UI can update accordingly)
  VoidCallback? onDisconnected;

  bool get isConnected => _remoteSocket != null;
  String? get connectedHost => _connectedHost;

  // ---------------------------------------------------------------------------
  // Certificate helpers
  // ---------------------------------------------------------------------------

  Future<SecurityContext> _getSecurityContext() async {
    await _ensureClientCert();
    final ctx = SecurityContext(withTrustedRoots: false);
    ctx.useCertificateChainBytes(utf8.encode(_clientCertPem!));
    ctx.usePrivateKeyBytes(utf8.encode(_clientKeyPem!));
    return ctx;
  }

  Future<void> _ensureClientCert() async {
    if (_clientCertPem != null && _clientKeyPem != null) return;
    final prefs = await SharedPreferences.getInstance();
    var cert = prefs.getString(_prefCertKey);
    var key = prefs.getString(_prefPrivKey);

    if (cert == null || key == null) {
      final pair = CryptoUtils.generateRSAKeyPair(keySize: 2048);
      final privKey = pair.privateKey as RSAPrivateKey;
      final pubKey = pair.publicKey as RSAPublicKey;
      final dn = {'CN': 'TVLinkRemote', 'O': 'TVLink'};
      final csr = X509Utils.generateRsaCsrPem(dn, privKey, pubKey);
      cert = X509Utils.generateSelfSignedCertificate(privKey, csr, 3650);
      key = CryptoUtils.encodeRSAPrivateKeyToPemPkcs1(privKey);
      await prefs.setString(_prefCertKey, cert);
      await prefs.setString(_prefPrivKey, key);
    }

    _clientCertPem = cert;
    _clientKeyPem = key;
  }

  // ---------------------------------------------------------------------------
  // Connect / disconnect
  // ---------------------------------------------------------------------------

  /// Connects to Android TV Remote Protocol v2 control port (6466) using mTLS.
  Future<void> connect(String host, {int port = 6466}) async {
    await _closeRemote();
    final ctx = await _getSecurityContext();
    _remoteSocket = await SecureSocket.connect(
      host,
      port,
      context: ctx,
      onBadCertificate: (_) => true,
      timeout: const Duration(seconds: 5),
    );
    _connectedHost = host;
    _connectedPort = port;

    _remoteSub = _remoteSocket!.listen(
      _handleRemotePacket,
      onError: (_) => _onRemoteSocketDone(),
      onDone: _onRemoteSocketDone,
    );

    // ── RemoteConfigure (field 1) ──────────────────────────────────────────
    // RemoteDeviceInfo fields: model(1), vendor(2), unknown1(3)=1, unknown2(4)="1.0.0"
    final model = utf8.encode('TVLink');
    final vendor = utf8.encode('Flutter');
    final pkgName = utf8.encode('com.tvlink.remote');
    final appVer = utf8.encode('1.0.1');
    final deviceInfo = <int>[
      0x0A, ..._encodeVarint(model.length), ...model,
      0x12, ..._encodeVarint(vendor.length), ...vendor,
      0x18, 0x01, // unknown1 = 1
      0x22, ..._encodeVarint(appVer.length), ...appVer,
      0x2A, ..._encodeVarint(pkgName.length), ...pkgName,
      0x32, ..._encodeVarint(appVer.length), ...appVer,
    ];
    final configMsg = <int>[
      0x08, 0xEE, 0x04, // code1 = 622
      0x12, ..._encodeVarint(deviceInfo.length), ...deviceInfo,
    ];
    // RemoteMessage field 1 (remote_configure) = tag 0x0A
    _sendRemote([0x0A, ..._encodeVarint(configMsg.length), ...configMsg]);

    // ── RemoteSetActive (field 2) active=1 ────────────────────────────────
    // tag = (2 << 3) | 2 = 0x12
    final setActive = <int>[0x08, 0x01]; // active = 1
    _sendRemote([0x12, ..._encodeVarint(setActive.length), ...setActive]);

    // Start keepalive pings every 10s (TV drops idle connections after ~20s)
    _startPingTimer();
  }

  void _onRemoteSocketDone() {
    _cancelPingTimer();
    _remoteSocket = null;
    _remoteSub?.cancel();
    _remoteSub = null;
    _connectedHost = null;
    onDisconnected?.call();
  }

  void _startPingTimer() {
    _cancelPingTimer();
    _pingTimer = Timer.periodic(const Duration(seconds: 10), (_) {
      if (_remoteSocket != null) {
        // RemotePingResponse (field 9) val1=1 → we echo a ping to keep alive
        // tag = (9 << 3) | 2 = 0x4A
        final pingBody = <int>[0x08, 0x01];
        try {
          _sendRemote([0x4A, ..._encodeVarint(pingBody.length), ...pingBody]);
        } catch (_) {
          _onRemoteSocketDone();
        }
      }
    });
  }

  void _cancelPingTimer() {
    _pingTimer?.cancel();
    _pingTimer = null;
  }

  // ---------------------------------------------------------------------------
  // Pairing
  // ---------------------------------------------------------------------------

  /// Initiates Android TV Remote v2 pairing on port 6467.
  Future<void> startPairing(String host, {int pairingPort = 6467}) async {
    await _closePairing();
    final ctx = await _getSecurityContext();
    _pairingSocket = await SecureSocket.connect(
      host,
      pairingPort,
      context: ctx,
      onBadCertificate: (cert) {
        _serverCert = cert;
        return true;
      },
      timeout: const Duration(seconds: 5),
    );
    _serverCert = _pairingSocket!.peerCertificate ?? _serverCert;

    _pairingSub = _pairingSocket!.listen(
      _handlePairingBytes,
      onError: (_) => _closePairing(),
      onDone: () => _closePairing(),
    );

    // Step 1: PairingRequest
    _pairingAckCompleter = Completer<void>();
    final serviceName = utf8.encode('androidtvremote2');
    final clientName = utf8.encode('TV Link Remote');
    final reqBody = <int>[
      0x0A, ..._encodeVarint(serviceName.length), ...serviceName,
      0x12, ..._encodeVarint(clientName.length), ...clientName,
    ];
    _sendPairingOuter([
      0x08, 0x02,
      0x10, 0xC8, 0x01,
      0x52, ..._encodeVarint(reqBody.length), ...reqBody,
    ]);
    await _pairingAckCompleter!.future.timeout(const Duration(seconds: 5));

    // Step 2: PairingOption
    _pairingOptionCompleter = Completer<void>();
    final enc = <int>[0x08, 0x03, 0x10, 0x06];
    final optBody = <int>[
      0x0A, ..._encodeVarint(enc.length), ...enc,
      0x18, 0x01,
    ];
    _sendPairingOuter([
      0x08, 0x02,
      0x10, 0xC8, 0x01,
      0xA2, 0x01, ..._encodeVarint(optBody.length), ...optBody,
    ]);
    await _pairingOptionCompleter!.future.timeout(const Duration(seconds: 5));

    // Step 3: PairingConfiguration → TV shows PIN
    _pairingConfigCompleter = Completer<void>();
    final cfgBody = <int>[
      0x0A, ..._encodeVarint(enc.length), ...enc,
      0x10, 0x01,
    ];
    _sendPairingOuter([
      0x08, 0x02,
      0x10, 0xC8, 0x01,
      0xF2, 0x01, ..._encodeVarint(cfgBody.length), ...cfgBody,
    ]);
    await _pairingConfigCompleter!.future.timeout(const Duration(seconds: 5));
  }

  /// Submits the 6-character hex PIN shown on the TV.
  Future<bool> submitPairingPin(String hexPin) async {
    if (_pairingSocket == null || _serverCert == null) return false;
    final clean = hexPin.trim().toUpperCase();
    if (clean.length != 6) return false;

    final clientRsa = _extractRsaFromPem(_clientCertPem!);
    final serverRsa = _extractRsaFromDer(_serverCert!.der);

    final clientMod = _bigIntToBytes(clientRsa.modulus!);
    final clientExp = _bigIntToBytes(clientRsa.exponent!);
    final serverMod = _bigIntToBytes(serverRsa.modulus!);
    final serverExp = _bigIntToBytes(serverRsa.exponent!);
    final pinSuffixBytes = _hexToBytes(clean.substring(2));

    final digest = sha256.convert([
      ...clientMod,
      ...clientExp,
      ...serverMod,
      ...serverExp,
      ...pinSuffixBytes,
    ]);

    _pairingSecretCompleter = Completer<bool>();
    final secretBody = <int>[
      0x0A, ..._encodeVarint(digest.bytes.length), ...digest.bytes,
    ];
    _sendPairingOuter([
      0x08, 0x02,
      0x10, 0xC8, 0x01,
      0xC2, 0x02, ..._encodeVarint(secretBody.length), ...secretBody,
    ]);

    final ok = await _pairingSecretCompleter!.future
        .timeout(const Duration(seconds: 6), onTimeout: () => false);
    await _closePairing();
    return ok;
  }

  // ---------------------------------------------------------------------------
  // Key injection & app launch
  // ---------------------------------------------------------------------------

  Future<void> sendKey(int keyCode, {int direction = 3}) async {
    if (_remoteSocket == null) return;
    // RemoteKeyInject (field 10) tag = (10 << 3) | 2 = 0x52
    final inner = <int>[
      0x08, ..._encodeVarint(keyCode),
      0x10, ..._encodeVarint(direction),
    ];
    _sendRemote([0x52, ..._encodeVarint(inner.length), ...inner]);
  }

  /// Launches a TV app via its deep-link URI.
  /// Uses RemoteAppLinkLaunchRequest which is field 90 of RemoteMessage.
  /// tag = (90 << 3) | 2 = 722 = varint [0xD2, 0x05]
  Future<void> launchAppUri(String uri) async {
    if (_remoteSocket == null) return;
    final uriBytes = utf8.encode(uri);
    // RemoteAppLinkLaunchRequest: app_link (field 1) = tag 0x0A
    final inner = <int>[0x0A, ..._encodeVarint(uriBytes.length), ...uriBytes];
    // field 90, wire type 2 → varint tag 722 = 0xD2 0x05
    _sendRemote([0xD2, 0x05, ..._encodeVarint(inner.length), ...inner]);
  }

  // ---------------------------------------------------------------------------
  // Reconnect (call after screen-unlock / app resume)
  // ---------------------------------------------------------------------------

  /// Reconnects to the last known host. Call this from AppLifecycleListener
  /// when the app comes back to the foreground.
  Future<bool> reconnectIfNeeded() async {
    if (isConnected || _connectedHost == null) return isConnected;
    final host = _connectedHost!;
    final port = _connectedPort;
    try {
      await connect(host, port: port);
      return true;
    } catch (_) {
      return false;
    }
  }

  // ---------------------------------------------------------------------------
  // Internal send helpers
  // ---------------------------------------------------------------------------

  void _sendRemote(List<int> body) {
    try {
      _remoteSocket?.add(_wrapVarintFrame(body));
      _remoteSocket?.flush();
    } catch (_) {
      _onRemoteSocketDone();
    }
  }

  void _sendPairingOuter(List<int> body) {
    _pairingSocket?.add(_wrapVarintFrame(body));
    _pairingSocket?.flush();
  }

  // ---------------------------------------------------------------------------
  // Packet handlers
  // ---------------------------------------------------------------------------

  void _handlePairingBytes(Uint8List chunk) {
    _pairingBuffer.addAll(chunk);
    while (_pairingBuffer.isNotEmpty) {
      final lenRes = _readVarint(_pairingBuffer);
      if (lenRes == null) return;
      final msgLen = lenRes.$1;
      final headerLen = lenRes.$2;
      if (_pairingBuffer.length < headerLen + msgLen) return;
      final msg = _pairingBuffer.sublist(headerLen, headerLen + msgLen);
      _pairingBuffer.removeRange(0, headerLen + msgLen);
      _dispatchPairingMessage(msg);
    }
  }

  void _dispatchPairingMessage(List<int> msg) {
    if (msg.contains(0x5A) &&
        _pairingAckCompleter != null &&
        !_pairingAckCompleter!.isCompleted) {
      _pairingAckCompleter!.complete();
      return;
    }
    if (msg.length >= 2 &&
        _containsSubseq(msg, [0xA2, 0x01]) &&
        _pairingOptionCompleter != null &&
        !_pairingOptionCompleter!.isCompleted) {
      _pairingOptionCompleter!.complete();
      return;
    }
    if (_containsSubseq(msg, [0xFA, 0x01]) &&
        _pairingConfigCompleter != null &&
        !_pairingConfigCompleter!.isCompleted) {
      _pairingConfigCompleter!.complete();
      return;
    }
    if (_containsSubseq(msg, [0xCA, 0x02]) &&
        _pairingSecretCompleter != null &&
        !_pairingSecretCompleter!.isCompleted) {
      _pairingSecretCompleter!.complete(true);
      return;
    }
  }

  void _handleRemotePacket(Uint8List data) {
    // TV → Client: RemotePingRequest (field 8) tag=0x42
    // We respond with RemotePingResponse (field 9) tag=0x4A
    if (data.length >= 2 && data[0] == 0x42) {
      // Echo val1 from the request back in the response
      final pingBody = <int>[0x08, 0x01];
      _sendRemote([0x4A, ..._encodeVarint(pingBody.length), ...pingBody]);
    } else if (data.length >= 3 && data[1] == 0x42) {
      // framed packet
      final pingBody = <int>[0x08, 0x01];
      _sendRemote([0x4A, ..._encodeVarint(pingBody.length), ...pingBody]);
    }
  }

  // ---------------------------------------------------------------------------
  // RSA key extraction
  // ---------------------------------------------------------------------------

  RSAPublicKey _extractRsaFromPem(String pem) {
    final data = X509Utils.x509CertificateFromPem(pem);
    final raw = data.publicKeyData?.bytes;
    if (raw != null && raw.isNotEmpty) {
      final cleaned = raw.replaceAll(RegExp(r'\s+'), '');
      final isHex =
          RegExp(r'^[0-9a-fA-F]+$').hasMatch(cleaned) && cleaned.length.isEven;
      final keyBytes = Uint8List.fromList(
        isHex ? _hexToBytes(cleaned) : base64Decode(cleaned),
      );
      try {
        return CryptoUtils.rsaPublicKeyFromDERBytes(keyBytes);
      } catch (_) {
        return CryptoUtils.rsaPublicKeyFromDERBytesPkcs1(keyBytes);
      }
    }
    throw StateError('Unable to extract RSA public key');
  }

  RSAPublicKey _extractRsaFromDer(Uint8List der) {
    final b64 = base64Encode(der);
    final lines = <String>[];
    for (var i = 0; i < b64.length; i += 64) {
      final end = (i + 64 < b64.length) ? i + 64 : b64.length;
      lines.add(b64.substring(i, end));
    }
    final pem =
        '${X509Utils.BEGIN_CERT}\n${lines.join('\n')}\n${X509Utils.END_CERT}';
    return _extractRsaFromPem(pem);
  }

  // ---------------------------------------------------------------------------
  // Utility
  // ---------------------------------------------------------------------------

  List<int> _bigIntToBytes(BigInt number) {
    var hex = number.toRadixString(16);
    if (hex.length.isOdd) hex = '0$hex';
    return _hexToBytes(hex);
  }

  List<int> _hexToBytes(String hex) {
    final out = <int>[];
    for (var i = 0; i < hex.length; i += 2) {
      out.add(int.parse(hex.substring(i, i + 2), radix: 16));
    }
    return out;
  }

  bool _containsSubseq(List<int> data, List<int> seq) {
    for (int i = 0; i <= data.length - seq.length; i++) {
      bool match = true;
      for (int j = 0; j < seq.length; j++) {
        if (data[i + j] != seq[j]) {
          match = false;
          break;
        }
      }
      if (match) return true;
    }
    return false;
  }

  (int, int)? _readVarint(List<int> buf) {
    int result = 0;
    int shift = 0;
    for (int i = 0; i < buf.length; i++) {
      final b = buf[i];
      result |= (b & 0x7F) << shift;
      if ((b & 0x80) == 0) return (result, i + 1);
      shift += 7;
    }
    return null;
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

  // ---------------------------------------------------------------------------
  // Cleanup
  // ---------------------------------------------------------------------------

  Future<void> _closePairing() async {
    await _pairingSub?.cancel();
    _pairingSub = null;
    await _pairingSocket?.close();
    _pairingSocket = null;
    _pairingBuffer.clear();
  }

  Future<void> _closeRemote() async {
    _cancelPingTimer();
    await _remoteSub?.cancel();
    _remoteSub = null;
    await _remoteSocket?.close();
    _remoteSocket = null;
    // keep _connectedHost so reconnectIfNeeded can use it
  }

  Future<void> disconnect() async {
    await _closePairing();
    _connectedHost = null;
    await _closeRemote();
  }
}

// Typedef so we don't need flutter/foundation.dart in this service file
typedef VoidCallback = void Function();
