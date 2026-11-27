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

  final List<int> _pairingBuffer = [];
  Completer<void>? _pairingAckCompleter;
  Completer<void>? _pairingOptionCompleter;
  Completer<void>? _pairingConfigCompleter;
  Completer<bool>? _pairingSecretCompleter;

  bool get isConnected => _remoteSocket != null;
  String? get connectedHost => _connectedHost;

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
      cert = X509Utils.generateSelfSignedCertificate(
        privKey,
        csr,
        3650,
      );
      key = CryptoUtils.encodeRSAPrivateKeyToPemPkcs1(privKey);
      await prefs.setString(_prefCertKey, cert);
      await prefs.setString(_prefPrivKey, key);
    }

    _clientCertPem = cert;
    _clientKeyPem = key;
  }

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
    _remoteSub = _remoteSocket!.listen(
      _handleRemotePacket,
      onError: (_) => _closeRemote(),
      onDone: () => _closeRemote(),
    );

    // Send RemoteConfigure (client device info)
    final model = utf8.encode('TVLink');
    final vendor = utf8.encode('Flutter');
    final deviceInfo = <int>[
      0x0A, ..._encodeVarint(model.length), ...model,
      0x12, ..._encodeVarint(vendor.length), ...vendor,
      0x18, 0x01,
      0x22, 0x05, 0x31, 0x2E, 0x30, 0x2E, 0x30,
    ];
    final configMsg = <int>[
      0x08, 0xEE, 0x04, // code1 = 622 (supports keys + app links)
      0x12, ..._encodeVarint(deviceInfo.length), ...deviceInfo,
    ];
    final outer = <int>[0x0A, ..._encodeVarint(configMsg.length), ...configMsg];
    _remoteSocket!.add(_wrapVarintFrame(outer));
    await _remoteSocket!.flush();
  }

  /// Initiates Android TV Remote v2 pairing on port 6467 so the TV shows the 6-char PIN.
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

    // Step 1: PairingRequest (field 10 = 0x52)
    _pairingAckCompleter = Completer<void>();
    final serviceName = utf8.encode('androidtvremote2');
    final clientName = utf8.encode('TV Link Remote');
    final reqBody = <int>[
      0x0A, ..._encodeVarint(serviceName.length), ...serviceName,
      0x12, ..._encodeVarint(clientName.length), ...clientName,
    ];
    _sendPairingOuter([
      0x08, 0x02, // protocol_version = 2
      0x10, 0xC8, 0x01, // status = STATUS_OK (200)
      0x52, ..._encodeVarint(reqBody.length), ...reqBody,
    ]);
    await _pairingAckCompleter!.future.timeout(const Duration(seconds: 5));

    // Step 2: PairingOption (field 20 = 0xA2 0x01)
    _pairingOptionCompleter = Completer<void>();
    final enc = <int>[0x08, 0x03, 0x10, 0x06]; // HEXADECIMAL, length 6
    final optBody = <int>[
      0x0A, ..._encodeVarint(enc.length), ...enc,
      0x18, 0x01, // preferred_role = INPUT
    ];
    _sendPairingOuter([
      0x08, 0x02,
      0x10, 0xC8, 0x01,
      0xA2, 0x01, ..._encodeVarint(optBody.length), ...optBody,
    ]);
    await _pairingOptionCompleter!.future.timeout(const Duration(seconds: 5));

    // Step 3: PairingConfiguration (field 30 = 0xF2 0x01) -> TV displays PIN now!
    _pairingConfigCompleter = Completer<void>();
    final cfgBody = <int>[
      0x0A, ..._encodeVarint(enc.length), ...enc,
      0x10, 0x01, // client_role = INPUT
    ];
    _sendPairingOuter([
      0x08, 0x02,
      0x10, 0xC8, 0x01,
      0xF2, 0x01, ..._encodeVarint(cfgBody.length), ...cfgBody,
    ]);
    await _pairingConfigCompleter!.future.timeout(const Duration(seconds: 5));
  }

  /// Submits the 6-character hex PIN shown on the TV using SHA-256 cert-modulus challenge.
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
    // PairingSecret (field 40 = 0xC2 0x02)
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

  Future<void> sendKey(int keyCode, {int direction = 3}) async {
    if (_remoteSocket == null) return;
    final inner = <int>[
      0x08, ..._encodeVarint(keyCode),
      0x10, ..._encodeVarint(direction),
    ];
    final outer = <int>[0x52, ..._encodeVarint(inner.length), ...inner];
    _remoteSocket!.add(_wrapVarintFrame(outer));
    await _remoteSocket!.flush();
  }

  Future<void> launchAppUri(String uri) async {
    if (_remoteSocket == null) return;
    final uriBytes = utf8.encode(uri);
    final inner = <int>[0x0A, ..._encodeVarint(uriBytes.length), ...uriBytes];
    final outer = <int>[0xAA, 0x03, ..._encodeVarint(inner.length), ...inner];
    _remoteSocket!.add(_wrapVarintFrame(outer));
    await _remoteSocket!.flush();
  }

  void _sendPairingOuter(List<int> body) {
    _pairingSocket?.add(_wrapVarintFrame(body));
    _pairingSocket?.flush();
  }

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
    // Check for PairingRequestAck (field 11 -> tag 0x5A)
    if (msg.contains(0x5A) && _pairingAckCompleter != null && !_pairingAckCompleter!.isCompleted) {
      _pairingAckCompleter!.complete();
      return;
    }
    // Check for PairingOption (field 20 -> tag 0xA2 0x01)
    if (msg.length >= 2 && _containsSubseq(msg, [0xA2, 0x01]) && _pairingOptionCompleter != null && !_pairingOptionCompleter!.isCompleted) {
      _pairingOptionCompleter!.complete();
      return;
    }
    // Check for PairingConfigurationAck (field 31 -> tag 0xFA 0x01)
    if (_containsSubseq(msg, [0xFA, 0x01]) && _pairingConfigCompleter != null && !_pairingConfigCompleter!.isCompleted) {
      _pairingConfigCompleter!.complete();
      return;
    }
    // Check for PairingSecretAck (field 41 -> tag 0xCA 0x02)
    if (_containsSubseq(msg, [0xCA, 0x02]) && _pairingSecretCompleter != null && !_pairingSecretCompleter!.isCompleted) {
      _pairingSecretCompleter!.complete(true);
      return;
    }
  }

  void _handleRemotePacket(Uint8List data) {
    // Respond to RemotePingRequest (field 8 = 0x42) with RemotePingResponse (field 9 = 0x4A)
    if (data.length >= 3 && data[1] == 0x42) {
      _remoteSocket?.add(_wrapVarintFrame([0x4A, 0x02, 0x08, 0x01]));
    }
  }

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

  Future<void> _closePairing() async {
    await _pairingSub?.cancel();
    _pairingSub = null;
    await _pairingSocket?.close();
    _pairingSocket = null;
    _pairingBuffer.clear();
  }

  Future<void> _closeRemote() async {
    await _remoteSub?.cancel();
    _remoteSub = null;
    await _remoteSocket?.close();
    _remoteSocket = null;
    _connectedHost = null;
  }

  Future<void> disconnect() async {
    await _closePairing();
    await _closeRemote();
  }
}
