import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'l900_protocol_config.dart';

typedef VideoUnitCallback = void Function(DecodedVideoUnit unit);

/// Cliente RTSP leve em Dart puro (suporta RTP/AVP/TCP interleaved `$` e
/// fallback RTP/UDP + heartbeat `01 01` na UDP 7099 para drones KY UFO / CooingDV).
class RtspStreamClient {
  final String host;
  final int port;
  final String path;
  final bool send7099Heartbeat;
  final VideoUnitCallback onUnit;
  final void Function(String tag)? onConnected;

  Socket? _tcp;
  RawDatagramSocket? _udpRtp;
  RawDatagramSocket? _udpHeartbeat;
  Timer? _keepaliveTimer;
  Timer? _hbTimer;
  final List<int> _rxBuf = [];
  final RtpVideoReassembler _reassembler = RtpVideoReassembler();

  String _sessionId = '';
  String _controlUrl = '';
  String _stage = 'idle'; // options, describe, setup, play, streaming
  int _cseq = 1;
  bool _isMjpeg = true;
  bool _isHevc = false;
  int? _videoPayloadType;
  int _interleavedChannel = 0;
  bool _udpFallbackTried = false;
  bool _closed = false;
  int _rtpPort = 40010;

  RtspStreamClient({
    required this.host,
    required this.port,
    required this.path,
    this.send7099Heartbeat = false,
    required this.onUnit,
    this.onConnected,
  });

  String get _rtspUrl => 'rtsp://$host:$port${path.startsWith('/') ? path : '/$path'}';

  Future<bool> start({Duration timeout = const Duration(seconds: 2)}) async {
    if (_closed) return false;
    try {
      if (send7099Heartbeat) {
        await _start7099Heartbeat();
      }
      _tcp = await Socket.connect(host, port, timeout: timeout);
      if (_closed) {
        await close();
        return false;
      }

      _tcp!.listen(
        _onTcpData,
        onError: (_) => close(),
        onDone: () => close(),
      );

      _stage = 'options';
      _sendRequest('OPTIONS', _rtspUrl);
      return true;
    } catch (_) {
      await close();
      return false;
    }
  }

  Future<void> _start7099Heartbeat() async {
    try {
      _udpHeartbeat = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
      final target = InternetAddress(host);
      _udpHeartbeat?.send(const [0x01, 0x01], target, 7099);
      _hbTimer?.cancel();
      _hbTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!_closed) {
          _udpHeartbeat?.send(const [0x01, 0x01], target, 7099);
        }
      });
    } catch (_) {}
  }

  void _sendRequest(String method, String url, [String extraHeaders = '']) {
    if (_tcp == null || _closed) return;
    final sb = StringBuffer()
      ..write('$method $url RTSP/1.0\r\n')
      ..write('CSeq: ${_cseq++}\r\n')
      ..write('User-Agent: SkyFlyL900/1.1\r\n');
    if (_sessionId.isNotEmpty) {
      sb.write('Session: $_sessionId\r\n');
    }
    if (extraHeaders.isNotEmpty) {
      sb.write(extraHeaders);
    }
    sb.write('\r\n');
    try {
      _tcp!.add(utf8.encode(sb.toString()));
    } catch (_) {}
  }

  void _onTcpData(Uint8List data) {
    if (_closed) return;
    if (_rxBuf.length + data.length > 512 * 1024) {
      _rxBuf.clear();
    }
    _rxBuf.addAll(data);

    int consumed = 0;
    while (consumed < _rxBuf.length) {
      final b0 = _rxBuf[consumed];

      // Interleaved RTP packet: '$' + channel(1B) + len(2B big-endian)
      if (b0 == 0x24) {
        if (consumed + 4 > _rxBuf.length) break;
        final channel = _rxBuf[consumed + 1];
        final pktLen = (_rxBuf[consumed + 2] << 8) | _rxBuf[consumed + 3];
        if (consumed + 4 + pktLen > _rxBuf.length) break;
        if (channel == _interleavedChannel && pktLen > 0) {
          final rtp = Uint8List.fromList(
            _rxBuf.sublist(consumed + 4, consumed + 4 + pktLen),
          );
          final units = _reassembler.feedPacket(
            rtp,
            sourceTag: 'RTSP:$port$path',
            isHevc: _isHevc,
            expectedPayloadType: _videoPayloadType,
          );
          for (final u in units) {
            onUnit(u);
          }
        }
        consumed += 4 + pktLen;
        continue;
      }

      // Texto RTSP ("RTSP/1.0 ...")
      if (consumed + 4 <= _rxBuf.length &&
          _rxBuf[consumed] == 0x52 &&
          _rxBuf[consumed + 1] == 0x54 &&
          _rxBuf[consumed + 2] == 0x53 &&
          _rxBuf[consumed + 3] == 0x50) {
        int hdrEndByte = -1;
        for (int idx = consumed; idx + 3 < _rxBuf.length; idx++) {
          if (_rxBuf[idx] == 0x0D &&
              _rxBuf[idx + 1] == 0x0A &&
              _rxBuf[idx + 2] == 0x0D &&
              _rxBuf[idx + 3] == 0x0A) {
            hdrEndByte = idx;
            break;
          }
        }
        if (hdrEndByte < 0) break;

        final headers = utf8.decode(
          _rxBuf.sublist(consumed, hdrEndByte),
          allowMalformed: true,
        );
        final lower = headers.toLowerCase();
        int contentLen = 0;
        final clMatch = RegExp(r'content-length:\s*(\d+)').firstMatch(lower);
        if (clMatch != null) {
          contentLen = int.tryParse(clMatch.group(1) ?? '0') ?? 0;
        }
        final hdrByteLen = (hdrEndByte - consumed) + 4;
        if (consumed + hdrByteLen + contentLen > _rxBuf.length) break;

        final bodyBytes = _rxBuf.sublist(
          consumed + hdrByteLen,
          consumed + hdrByteLen + contentLen,
        );
        final body = utf8.decode(bodyBytes, allowMalformed: true);
        _handleRtspResponse(headers, body);
        consumed += hdrByteLen + contentLen;
        continue;
      }

      consumed++;
    }

    if (consumed > 0) {
      _rxBuf.removeRange(0, consumed);
    }
  }

  void _handleRtspResponse(String headers, String body) {
    final firstLine = headers.split('\r\n').first;
    final statusMatch = RegExp(r'RTSP/\d+\.\d+\s+(\d+)').firstMatch(firstLine);
    final code = int.tryParse(statusMatch?.group(1) ?? '200') ?? 200;

    final sessMatch = RegExp(r'session:\s*([^;\r\n]+)', caseSensitive: false)
        .firstMatch(headers);
    if (sessMatch != null) {
      _sessionId = sessMatch.group(1)!.trim();
    }

    final interMatch =
        RegExp(r'interleaved=(\d+)', caseSensitive: false).firstMatch(headers);
    if (interMatch != null) {
      _interleavedChannel = int.tryParse(interMatch.group(1) ?? '0') ?? 0;
    }

    if (body.isNotEmpty) {
      _parseSdp(body);
    }

    if (_stage == 'setup' && code == 461 && !_udpFallbackTried) {
      _udpFallbackTried = true;
      _setupUdpTransport();
      return;
    }

    if (code >= 400) {
      close();
      return;
    }

    if (_stage == 'options') {
      _stage = 'describe';
      _sendRequest('DESCRIBE', _rtspUrl, 'Accept: application/sdp\r\n');
    } else if (_stage == 'describe') {
      _stage = 'setup';
      final ctrl = _controlUrl.isEmpty ? _rtspUrl : _controlUrl;
      _sendRequest(
        'SETUP',
        ctrl,
        'Transport: RTP/AVP/TCP;unicast;interleaved=0-1\r\n',
      );
    } else if (_stage == 'setup') {
      _stage = 'play';
      _sendRequest('PLAY', _rtspUrl, 'Range: npt=0.000-\r\n');
    } else if (_stage == 'play') {
      _stage = 'streaming';
      onConnected?.call('RTSP :$port$path (${_isMjpeg ? "MJPEG" : (_isHevc ? "H.265" : "H.264")})');
      _keepaliveTimer?.cancel();
      _keepaliveTimer = Timer.periodic(const Duration(seconds: 5), (_) {
        if (!_closed) {
          _sendRequest('GET_PARAMETER', _rtspUrl);
        }
      });
    }
  }

  Future<void> _setupUdpTransport() async {
    try {
      _udpRtp = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
      _rtpPort = _udpRtp!.port;
      _udpRtp!.listen((event) {
        if (event == RawSocketEvent.read) {
          while (true) {
            final dg = _udpRtp?.receive();
            if (dg == null) break;
            final units = _reassembler.feedPacket(
              dg.data,
              sourceTag: 'RTSP-UDP:$port$path',
              isHevc: _isHevc,
              expectedPayloadType: _videoPayloadType,
            );
            for (final u in units) {
              onUnit(u);
            }
          }
        }
      });
      final ctrl = _controlUrl.isEmpty ? _rtspUrl : _controlUrl;
      _sendRequest(
        'SETUP',
        ctrl,
        'Transport: RTP/AVP;unicast;client_port=$_rtpPort-${_rtpPort + 1}\r\n',
      );
    } catch (_) {
      close();
    }
  }

  void _parseSdp(String sdp) {
    bool inVideo = false;
    for (final rawLine in sdp.split(RegExp(r'\r?\n'))) {
      final line = rawLine.trim();
      final lower = line.toLowerCase();
      if (lower.startsWith('m=video')) {
        inVideo = true;
        final parts = lower.split(RegExp(r'\s+'));
        if (parts.length >= 4) {
          final firstPt = int.tryParse(parts[3]);
          if (firstPt != null) {
            _videoPayloadType = firstPt;
            if (firstPt == 26) _isMjpeg = true;
          }
        }
      } else if (lower.startsWith('m=')) {
        inVideo = false;
      } else if (inVideo && lower.startsWith('a=rtpmap:')) {
        final ptMatch = RegExp(r'a=rtpmap:(\d+)').firstMatch(lower);
        final ptVal = ptMatch != null ? int.tryParse(ptMatch.group(1)!) : null;
        if (lower.contains('jpeg/')) {
          _isMjpeg = true;
          _isHevc = false;
          _videoPayloadType = ptVal ?? 26;
        } else if (lower.contains('h265/') || lower.contains('hevc/')) {
          _isMjpeg = false;
          _isHevc = true;
          if (ptVal != null) _videoPayloadType = ptVal;
        } else if (lower.contains('h264/')) {
          _isMjpeg = false;
          _isHevc = false;
          if (ptVal != null) _videoPayloadType = ptVal;
        }
      } else if (inVideo && lower.startsWith('a=control:')) {
        final ctrl = line.substring(10).trim();
        if (ctrl.startsWith('rtsp://')) {
          _controlUrl = ctrl;
        } else if (ctrl.isNotEmpty && ctrl != '*') {
          _controlUrl =
              '$_rtspUrl${_rtspUrl.endsWith('/') || ctrl.startsWith('/') ? '' : '/'}$ctrl';
        }
      } else if (inVideo && lower.startsWith('a=fmtp:')) {
        for (final key in [
          'sprop-parameter-sets=',
          'sprop-sps=',
          'sprop-pps=',
        ]) {
          final kIdx = line.indexOf(key);
          if (kIdx < 0) continue;
          final vStart = kIdx + key.length;
          final semi = line.indexOf(';', vStart);
          final val = semi < 0 ? line.substring(vStart) : line.substring(vStart, semi);
          for (final b64 in val.split(',')) {
            try {
              final nal = base64Decode(b64.trim());
              if (nal.isNotEmpty) {
                _reassembler.pushCsdNal(nal, isHevc: _isHevc);
              }
            } catch (_) {}
          }
        }
      }
    }
  }

  Future<void> close() async {
    _closed = true;
    _keepaliveTimer?.cancel();
    _hbTimer?.cancel();
    try {
      await _tcp?.close();
    } catch (_) {}
    _tcp = null;
    _udpRtp?.close();
    _udpRtp = null;
    _udpHeartbeat?.close();
    _udpHeartbeat = null;
  }
}

/// Cliente HTTP MJPEG leve em Dart puro (`/?action=stream`, `/video`, `/mjpeg`).
class HttpMjpegClient {
  final String host;
  final int port;
  final String path;
  final VideoUnitCallback onUnit;
  final void Function(String tag)? onConnected;

  Socket? _tcp;
  final BytesBuilder _buf = BytesBuilder(copy: false);
  bool _inJpeg = false;
  int _lastByte = -1;
  bool _closed = false;
  bool _announced = false;

  HttpMjpegClient({
    required this.host,
    required this.port,
    required this.path,
    required this.onUnit,
    this.onConnected,
  });

  Future<bool> start({Duration timeout = const Duration(seconds: 2)}) async {
    if (_closed) return false;
    try {
      _tcp = await Socket.connect(host, port, timeout: timeout);
      if (_closed) {
        await close();
        return false;
      }

      _tcp!.listen(
        _onData,
        onError: (_) => close(),
        onDone: () => close(),
      );

      final req = 'GET $path HTTP/1.1\r\n'
          'Host: $host:$port\r\n'
          'Connection: keep-alive\r\n\r\n';
      _tcp!.add(utf8.encode(req));
      return true;
    } catch (_) {
      await close();
      return false;
    }
  }

  void _onData(Uint8List chunk) {
    if (_closed) return;
    for (int i = 0; i < chunk.length; i++) {
      final b = chunk[i];
      if (!_inJpeg) {
        if (_lastByte == 0xFF && b == 0xD8) {
          _buf.clear();
          _buf.addByte(0xFF);
          _buf.addByte(0xD8);
          _inJpeg = true;
        }
      } else {
        if (_buf.length > 1500 * 1024) {
          _buf.clear();
          _inJpeg = false;
        } else {
          _buf.addByte(b);
          if (_lastByte == 0xFF && b == 0xD9 && _buf.length >= 4) {
            final bytes = _buf.takeBytes();
            _inJpeg = false;
            if (!_announced) {
              _announced = true;
              onConnected?.call('HTTP MJPEG :$port$path');
            }
            onUnit(DecodedVideoUnit(
              kind: VideoPayloadKind.jpeg,
              data: bytes,
              transportTag: 'HTTP MJPEG :$port$path',
            ));
          }
        }
      }
      _lastByte = b;
    }
  }

  Future<void> close() async {
    _closed = true;
    try {
      await _tcp?.close();
    } catch (_) {}
    _tcp = null;
  }
}

/// Cliente Lewei TCP:7060 (`lewei_cmd\0`) entregando H.264 Annex-B.
class LeweiTcpClient {
  final String host;
  final int port;
  final VideoUnitCallback onUnit;
  final void Function(String tag)? onConnected;

  Socket? _tcp;
  Timer? _keepalive;
  final LeweiTcpParser _parser = LeweiTcpParser();
  bool _closed = false;
  bool _announced = false;

  LeweiTcpClient({
    required this.host,
    this.port = 7060,
    required this.onUnit,
    this.onConnected,
  });

  Future<bool> start({Duration timeout = const Duration(seconds: 2)}) async {
    if (_closed) return false;
    try {
      _tcp = await Socket.connect(host, port, timeout: timeout);
      if (_closed) {
        await close();
        return false;
      }

      _tcp!.listen(
        (data) {
          if (_closed) return;
          final units = _parser.feed(data);
          if (units.isNotEmpty && !_announced) {
            _announced = true;
            onConnected?.call('Lewei TCP:$port H.264');
          }
          for (final u in units) {
            onUnit(u);
          }
        },
        onError: (_) => close(),
        onDone: () => close(),
      );

      // Command 2 arg 1 = Start HD stream
      _tcp!.add(L900ProtocolConfig.buildLeweiCmd(2, 1));
      _keepalive?.cancel();
      _keepalive = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!_closed) {
          try {
            _tcp?.add(L900ProtocolConfig.buildLeweiCmd(1, 0));
          } catch (_) {}
        }
      });
      return true;
    } catch (_) {
      await close();
      return false;
    }
  }

  Future<void> close() async {
    _closed = true;
    _keepalive?.cancel();
    try {
      _tcp?.add(L900ProtocolConfig.buildLeweiCmd(3, 0));
      await _tcp?.close();
    } catch (_) {}
    _tcp = null;
  }
}

/// Metadados extraídos de `http://<ip>:8080/mnt/spiflash/res/dev_desc.txt` (`AppUtils.parseDeviceDescTxt`).
class JieliDeviceDesc {
  final int videoFormat; // 0 = JPEG, 1 = H.264 (default RxDrone = 1)
  final int netMode; // 0 = TCP (2229/2224/2225, default RxDrone = 0), 1 = UDP (2229)
  final bool rearSupported;
  final String protocolVersion; // "0"=i, "1"=FH>, "2"=g, "3"=HY 0x58/0x68, "4"=WS 0xFFFE, "5"=i(true), "6"=DA 0xA55A
  final String productsModel;
  final String firmwareVersion;
  final String deviceType;
  final String cameraType;
  final String rawText;

  const JieliDeviceDesc({
    this.videoFormat = 1,
    this.netMode = 0,
    this.rearSupported = false,
    this.protocolVersion = '',
    this.productsModel = '',
    this.firmwareVersion = '',
    this.deviceType = '',
    this.cameraType = '',
    this.rawText = '',
  });
}

/// Busca `dev_desc.txt` na porta HTTP 8080 (ou HTTP 80) como `CommunicationService` no RxDrone.
Future<JieliDeviceDesc?> fetchJieliDeviceDesc(
  String host, {
  Duration timeout = const Duration(milliseconds: 900),
}) async {
  final urls = <String>[
    'http://$host:8080/mnt/spiflash/res/dev_desc.txt',
    'http://$host:8080/mnt/sd0/dev_desc.txt',
    'http://$host:8080/dev_desc.txt',
    'http://$host/mnt/spiflash/res/dev_desc.txt',
  ];
  final client = HttpClient()..connectionTimeout = timeout;
  try {
    for (final url in urls) {
      try {
        final req = await client.getUrl(Uri.parse(url)).timeout(timeout);
        final resp = await req.close().timeout(timeout);
        if (resp.statusCode != 200) continue;
        final body = await resp.transform(utf8.decoder).join().timeout(timeout);
        if (body.trim().isEmpty) continue;
        final parsed = jsonDecode(body);
        if (parsed is! Map<String, dynamic>) continue;
        final rtsType = '${parsed['rts_type'] ?? '1'}';
        final netType = '${parsed['net_type'] ?? '0'}';
        final behind = parsed['behind_support'];
        final rearOk = behind is List && behind.isNotEmpty;
        return JieliDeviceDesc(
          videoFormat: rtsType == '0' ? 0 : 1,
          netMode: netType == '1' ? 1 : 0,
          rearSupported: rearOk,
          protocolVersion: '${parsed['protocol_version'] ?? ''}'.trim(),
          productsModel: '${parsed['products_model'] ?? parsed['product_type'] ?? ''}'.trim(),
          firmwareVersion: '${parsed['firmware_version'] ?? ''}'.trim(),
          deviceType: '${parsed['device_type'] ?? ''}'.trim(),
          cameraType: '${parsed['camera_type'] ?? ''}'.trim(),
          rawText: body,
        );
      } catch (_) {}
    }
    return null;
  } finally {
    client.close(force: true);
  }
}

/// Cliente TCP de vídeo do `libjl_player.so` (`TCPRTStreamImpl` nas portas 2229, 2224 e 2225).
class JieLiTcpVideoClient {
  final String host;
  final int port;
  final VideoUnitCallback onUnit;
  final void Function(String tag)? onConnected;

  Socket? _tcp;
  late final JieLiTcpVideoParser _parser;
  bool _closed = false;
  bool _announced = false;

  JieLiTcpVideoClient({
    required this.host,
    required this.port,
    required this.onUnit,
    this.onConnected,
  }) {
    _parser = JieLiTcpVideoParser(transportTag: 'JieLi TCP:$port');
  }

  bool get isConnected => _tcp != null && !_closed;

  Future<bool> start({Duration timeout = const Duration(seconds: 2)}) async {
    if (_closed) return false;
    try {
      _tcp = await Socket.connect(host, port, timeout: timeout);
      if (_closed) {
        await close();
        return false;
      }
      _tcp!.listen(
        (data) {
          if (_closed) return;
          final units = _parser.feed(data);
          if (units.isNotEmpty && !_announced) {
            _announced = true;
            onConnected?.call('JieLi TCP:$port');
          }
          for (final u in units) {
            onUnit(u);
          }
        },
        onError: (_) => close(),
        onDone: () => close(),
      );
      return true;
    } catch (_) {
      await close();
      return false;
    }
  }

  Future<void> close() async {
    _closed = true;
    _parser.clear();
    try {
      await _tcp?.close();
    } catch (_) {}
    _tcp = null;
  }
}

/// Cliente TCP legado do `CommandHub` (`TCP:2222`: `"CTP:%04d %04d %04d "`):
/// envia inicialização `0029`, `0005`, `0011`, `0026`, `0056`, `0057`, `0061` (frontal) / `0050` (traseira)
/// e heartbeat `CTP:9999 9993 0000 ` a cada 4 segundos para liberar UDP:2224 em firmwares antigos.
class JieLiLegacyControlClient {
  final String host;
  final int port;
  final void Function(String tag)? onConnected;

  Socket? _tcp;
  Timer? _heartbeat;
  bool _closed = false;

  JieLiLegacyControlClient({
    required this.host,
    this.port = 2222,
    this.onConnected,
  });

  bool get isConnected => _tcp != null && !_closed;

  Future<bool> start({
    bool useRearCamera = false,
    Duration timeout = const Duration(seconds: 2),
  }) async {
    if (_closed) return false;
    try {
      _tcp = await Socket.connect(host, port, timeout: timeout);
      if (_closed) {
        await close();
        return false;
      }
      onConnected?.call('JieLi Legacy TCP:$port');
      _tcp!.listen(
        (_) {},
        onError: (_) => close(),
        onDone: () => close(),
      );

      _sendCmd(29, '0 1');
      _sendCmd(5, ' ');
      _sendCmd(11);
      _sendCmd(26);
      await Future.delayed(const Duration(milliseconds: 120));
      if (_closed || _tcp == null) return false;
      _sendCmd(56);
      _sendCmd(57);
      _sendCmd(useRearCamera ? 50 : 61);

      _heartbeat?.cancel();
      _heartbeat = Timer.periodic(const Duration(seconds: 4), (_) {
        if (!_closed) {
          _sendHeartbeat();
        }
      });
      return true;
    } catch (_) {
      await close();
      return false;
    }
  }

  void switchCamera(bool useRearCamera) {
    if (_closed || _tcp == null) return;
    _sendCmd(useRearCamera ? 50 : 61);
  }

  void _sendCmd(int cmd, [String params = '']) {
    try {
      _tcp?.add(L900ProtocolConfig.buildLegacyJieliFrame(1, cmd, params));
    } catch (_) {}
  }

  void _sendHeartbeat() {
    try {
      _tcp?.add(L900ProtocolConfig.buildLegacyJieliFrame(9999, 9993));
    } catch (_) {}
  }

  Future<void> close() async {
    _closed = true;
    _heartbeat?.cancel();
    try {
      await _tcp?.close();
    } catch (_) {}
    _tcp = null;
  }
}

