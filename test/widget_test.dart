import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:image/image.dart' as img;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:skyfly_l900/core/managers/drone_controller.dart';
import 'package:skyfly_l900/core/managers/animated_gif_encoder.dart';
import 'package:skyfly_l900/core/managers/flight_alert_manager.dart';
import 'package:skyfly_l900/core/managers/flight_replay_video_exporter.dart';
import 'package:skyfly_l900/core/managers/flight_safety_monitor.dart';
import 'package:skyfly_l900/core/managers/follow_activity_log.dart';
import 'package:skyfly_l900/core/managers/geo_zone_service.dart';
import 'package:skyfly_l900/core/managers/offline_map_cache_manager.dart';
import 'package:skyfly_l900/core/managers/offline_tile_sniffer.dart';
import 'package:skyfly_l900/core/managers/smart_battery_rth_manager.dart';
import 'package:skyfly_l900/core/managers/storage_manager.dart';
import 'package:skyfly_l900/core/managers/visual_body_tracker.dart';
import 'package:skyfly_l900/core/models/drone_telemetry.dart';
import 'package:skyfly_l900/core/models/flight_log.dart';
import 'package:skyfly_l900/core/models/flight_record.dart';
import 'package:skyfly_l900/core/models/flight_settings.dart';
import 'package:skyfly_l900/core/models/geo_zone.dart';
import 'package:skyfly_l900/core/protocol/drone_protocol_adapter.dart';
import 'package:skyfly_l900/core/protocol/h264_native_decoder.dart';
import 'package:skyfly_l900/core/protocol/l900_protocol_config.dart';
import 'package:skyfly_l900/core/protocol/l900_udp_adapter.dart';
import 'package:skyfly_l900/main.dart';
import 'package:skyfly_l900/ui/screens/album_screen.dart';
import 'package:skyfly_l900/ui/screens/flight_hud_screen.dart';
import 'package:skyfly_l900/ui/screens/flight_replay_screen.dart';
import 'package:skyfly_l900/ui/screens/profile_screen.dart';
import 'package:skyfly_l900/ui/widgets/flight_alert_banner.dart';
import 'package:skyfly_l900/ui/widgets/virtual_joystick.dart';

void main() {
  test('SmartBatteryRTHManager calcula reserva amarela e alerta crítico', () {
    final manager = SmartBatteryRTHManager();
    const settings = FlightSettings(
      autoRthAltitudeMeters: 30.0,
      rthReturnSpeedMs: 6.0,
      rthSafetyMarginPercent: 12.0,
      criticalBatteryPercent: 20.0,
    );

    final normal = manager.evaluate(
      telemetry: const DroneTelemetry(
        isMotorsArmed: true,
        altitudeMeters: 20.0,
        distanceToHomeMeters: 300.0,
        batteryPercent: 80.0,
        batteryVoltage: 7.95,
      ),
      settings: settings,
    );
    expect(normal.alertLevel, SmartBatteryAlertLevel.normal);
    expect(normal.requiredRthBatteryPercent, greaterThan(15.0));

    final critical = manager.evaluate(
      telemetry: const DroneTelemetry(
        isMotorsArmed: true,
        altitudeMeters: 20.0,
        distanceToHomeMeters: 300.0,
        batteryPercent: 19.0,
        batteryVoltage: 6.95,
      ),
      settings: settings,
    );
    expect(critical.alertLevel, SmartBatteryAlertLevel.criticalAutoRth);
  });

  testWidgets('SkyFlyApp renderiza HomeScreen com botão GO FLY', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(const SkyFlyApp());
    expect(find.text('GO FLY'), findsOneWidget);
    expect(find.text('LYZRC L900 PRO'), findsOneWidget);
  });

  test('L900ProtocolConfig gera pacotes binários FH<, S2X, CooingDV, BL60x e Lewei', () {
    final rocker = L900ProtocolConfig.buildFhRockerPacket(
      roll: 0x80,
      pitch: 0x80,
      throttle: 0x80,
      yaw: 0x80,
    );
    expect(rocker.length, 11);
    expect(rocker.sublist(0, 4), [0x46, 0x48, 0x3C, 0x6A]);
    expect(rocker[10], 0x6E);

    final takeoff = L900ProtocolConfig.buildFhCommandPacket(
      L900ProtocolConfig.funcPosiFlight,
      L900ProtocolConfig.funcDataTakeoff,
    );
    expect(takeoff.length, 8);
    expect(takeoff.sublist(0, 7), [0x46, 0x48, 0x3C, 0x68, 0x01, 0x00, 0x01]);
    expect(takeoff[7], 0x68);

    final s2x = L900ProtocolConfig.buildS2xControlPacket(
      roll: 0x80,
      pitch: 0x80,
      throttle: 0x90,
      yaw: 0x80,
    );
    expect(s2x.length, 11);
    expect(s2x.first, 0x66);
    expect(s2x.last, 0x99);

    final ack = L900ProtocolConfig.buildFlowBl60xAck(7, 0x0F);
    expect(ack.length, 48);
    expect(ack.sublist(0, 4), [0xEF, 0x02, 0x30, 0x00]);
    expect(ack[4], 7);
    expect(ack[8], 0x0F);

    final lw = L900ProtocolConfig.buildLeweiCmd(2, 1);
    expect(lw.length, 46);
    expect(utf8.decode(lw.sublist(0, 9)), 'lewei_cmd');
    expect(lw[10], 2);
    expect(lw[14], 1);
  });

  test('JieLiCtpStreamParser reconstroi frames CTP fragmentados e concatenados', () {
    final f1 = L900ProtocolConfig.buildJieliCtpFrame(
      'VIDEO_PARAM',
      '{"op":"NOTIFY","param":{"w":"640","h":"480","fps":"25","format":"0"}}',
    );
    final f2 = L900ProtocolConfig.buildJieliCtpFrame(
      'BAT_STATUS',
      '{"op":"NOTIFY","param":{"level":"84"}}',
    );
    final combined = [...f1, ...f2];
    final parser = JieLiCtpStreamParser();

    final partA = parser.feed(combined.sublist(0, 22));
    expect(partA, isEmpty);
    final partB = parser.feed(combined.sublist(22));
    expect(partB.length, 2);
    expect(partB[0].topic, 'VIDEO_PARAM');
    expect(partB[0].params['w'], '640');
    expect(partB[1].topic, 'BAT_STATUS');

    final tel = L900TelemetryParser.parseCtpMessage(partB[1]);
    expect(tel.hasUpdate, isTrue);
    expect(tel.batteryPercent, 84.0);
  });

  test('L900TelemetryParser decodifica protocolo exato RxDrone FH> (0x64, 0x65, 0x66, 0xA0) e S2X', () {
    // 1) Resposta 0x64 com rxID0..3 e checksum verificado em pacote 11B (0x6A)
    final initReply = Uint8List(23);
    initReply[0] = 0x46;
    initReply[1] = 0x48;
    initReply[2] = 0x3E;
    initReply[3] = 0x64;
    initReply[4] = 16;
    initReply[5] = 0;
    initReply.setRange(14, 18, [0x11, 0x22, 0x05, 0x03]); // key = (0x11+0x22-0x05-0x03) = 0x2B
    final initParsed = L900TelemetryParser.parseUdp(initReply);
    expect(initParsed.rxIdBytes, [0x11, 0x22, 0x05, 0x03]);

    final verifiedRocker = L900ProtocolConfig.buildFhRockerPacket(
      roll: 0x80,
      pitch: 0x80,
      throttle: 0x80,
      yaw: 0x80,
      rxId: initParsed.rxIdBytes,
    );
    // Count=7 (ímpar), portanto key 0x2B faz XOR 7 vezes = XOR 0x2B sobre 0x6E -> 0x45
    expect(verifiedRocker[10], 0x6E ^ 0x2B);

    // 2) Telemetria 0x65 (37B, payloadLen=30 -> frameLen=37) + evento 0x66 concatenado
    final pkt65 = Uint8List(37);
    pkt65[0] = 0x46;
    pkt65[1] = 0x48;
    pkt65[2] = 0x3E;
    pkt65[3] = 0x65;
    pkt65[4] = 30;
    pkt65[5] = 0;
    final bd = ByteData.sublistView(pkt65);
    bd.setUint16(6, 25, Endian.little); // roll +2.5°
    bd.setUint16(8, 65526, Endian.little); // pitch ~(0xffff-65526)/10 = -0.9°
    bd.setUint16(10, 900, Endian.little); // yaw = 360 - 90 = 270°
    pkt65[12] = (1 << 4) | 2; // flagBit1=1 (GPS), flagBit0=2 (Armed in flight)
    bd.setUint16(13, 420, Endian.little); // 42.0 m distance
    pkt65[15] = 35; // 3.5 m/s H
    bd.setInt16(16, 155, Endian.little); // 15.5 m altitude
    pkt65[18] = 12; // +1.2 m/s V
    pkt65[19] = 14 | 0x40; // 14 sats + IsLowVtg1
    pkt65[20] = 0x41; // gpsFine + planeGpsFine
    bd.setInt32(21, (-23.55052 * 1e7).round(), Endian.little);
    bd.setInt32(25, (-46.63331 * 1e7).round(), Endian.little);
    pkt65[29] = 77; // 77% bateria exata (planeBatVal)

    final pkt66 = Uint8List.fromList([0x46, 0x48, 0x3E, 0x66, 0x01, 0x00, 0x23, 0x00]);
    final pktA0 = Uint8List.fromList([0x46, 0x48, 0x3E, 0xA0, 0x01, 0x00, 0x01, 0x00]);
    final multi = Uint8List.fromList([...pkt65, ...pkt66, ...pktA0]);

    final tel = L900TelemetryParser.parseUdp(multi);
    expect(tel.hasUpdate, isTrue);
    expect(tel.altitudeMeters, closeTo(15.5, 0.01));
    expect(tel.distanceToHomeMeters, closeTo(42.0, 0.01));
    expect(tel.horizontalSpeedMs, closeTo(3.5, 0.01));
    expect(tel.verticalSpeedMs, closeTo(1.2, 0.01));
    expect(tel.satellites, 14);
    expect(tel.lowVoltageLevel, 1);
    expect(tel.batteryPercent, 77.0);
    expect(tel.gpsModeEnabled, isTrue);
    expect(tel.gpsLocationOk, isTrue);
    expect(tel.flightModeLabel, 'GPS');
    expect(tel.isMotorsArmed, isTrue);
    expect(tel.yawDeg, closeTo(270.0, 0.1));
    expect(tel.latitude!, closeTo(-23.55052, 0.0001));
    expect(tel.longitude!, closeTo(-46.63331, 0.0001));
    expect(tel.rcPhotoTrigger, isTrue);
    expect(tel.events.map((e) => e.code), containsAll(['cal_compass_vert', 'rc_photo']));

    // 3) Toggle Indoor (GPS OFF): flagBit1 = 8
    final indoorPkt = Uint8List.fromList(pkt65);
    indoorPkt[12] = (8 << 4) | 0; // flagBit1=8 (Indoor), flagBit0=0 (locked)
    ByteData.sublistView(indoorPkt).setInt16(16, 0, Endian.little);
    indoorPkt[29] = 64;
    final indoorTel = L900TelemetryParser.parseUdp(indoorPkt);
    expect(indoorTel.gpsModeEnabled, isFalse);
    expect(indoorTel.flightModeLabel, 'Indoor');
    expect(indoorTel.batteryPercent, 64.0);
    expect(indoorTel.isMotorsArmed, isFalse);

    // 4) Frame S2X 0x66 .. 0x99
    final s2xAck = Uint8List.fromList([
      0x66,
      0x81,
      0x00,
      63,
      0x00,
      0x00,
      0x81 ^ 0x00 ^ 63 ^ 0x00 ^ 0x00,
      0x99,
    ]);
    final tel2 = L900TelemetryParser.parseUdp(s2xAck);
    expect(tel2.hasUpdate, isTrue);
    expect(tel2.batteryPercent, 63.0);
  });

  test('JieLi2224FragmentReassembler remonta JPEG fragmentado fora de ordem', () {
    final jpeg = Uint8List.fromList([
      0xFF, 0xD8, 0xFF, 0xE0, 0x01, 0x02, 0x03, 0x04,
      0x05, 0x06, 0x07, 0x08, 0x09, 0x0A, 0xFF, 0xD9,
    ]);

    Uint8List buildPiece({
      required int kind,
      required int frameId,
      required int totalLen,
      required int offset,
      required Uint8List slice,
    }) {
      final hdr = Uint8List(20 + slice.length);
      final bd = ByteData.sublistView(hdr);
      hdr[0] = kind;
      bd.setUint16(2, slice.length, Endian.little);
      bd.setUint32(4, frameId, Endian.little);
      bd.setUint32(8, totalLen, Endian.little);
      bd.setUint32(12, offset, Endian.little);
      hdr.setRange(20, 20 + slice.length, slice);
      return hdr;
    }

    final reassembler = JieLi2224FragmentReassembler();
    final p1 = buildPiece(
      kind: 2,
      frameId: 42,
      totalLen: jpeg.length,
      offset: 8,
      slice: Uint8List.sublistView(jpeg, 8, 16),
    );
    final p0 = buildPiece(
      kind: 0x82,
      frameId: 42,
      totalLen: jpeg.length,
      offset: 0,
      slice: Uint8List.sublistView(jpeg, 0, 8),
    );

    expect(reassembler.feedDatagram(p1), isEmpty);
    final out = reassembler.feedDatagram(p0);
    expect(out.length, 1);
    expect(out.first.kind, VideoPayloadKind.jpeg);
    expect(out.first.data, jpeg);
  });

  test('RtpVideoReassembler sintetiza cabeçalho JPEG para RFC 2435 PT=26 e remonta H.264 FU-A', () {
    final rtpJpegPkt = Uint8List.fromList([
      0x80, 0x9A, 0x00, 0x01, 0x00, 0x00, 0x01, 0x00, 0x11, 0x22, 0x33, 0x44,
      0x00, 0x00, 0x00, 0x00, 0x01, 0x4B, 80, 60, // 640x480 Q=75
      0xAA, 0xBB, 0xCC, 0xDD,
    ]);
    final rtp = RtpVideoReassembler();
    final jpegUnits = rtp.feedPacket(rtpJpegPkt, sourceTag: 'TestUDP');
    expect(jpegUnits.length, 1);
    final bytes = jpegUnits.first.data;
    expect(bytes[0], 0xFF);
    expect(bytes[1], 0xD8);
    expect(bytes[bytes.length - 2], 0xFF);
    expect(bytes[bytes.length - 1], 0xD9);

    // FU-A H.264 IDR fragmentado em 2 pacotes RTP PT=96
    final fuStart = Uint8List.fromList([
      0x80, 0x60, 0x00, 0x02, 0x00, 0x00, 0x02, 0x00, 0x11, 0x22, 0x33, 0x44,
      0x7C, 0x85, 0x11, 0x22,
    ]);
    final fuEnd = Uint8List.fromList([
      0x80, 0xE0, 0x00, 0x03, 0x00, 0x00, 0x02, 0x00, 0x11, 0x22, 0x33, 0x44,
      0x7C, 0x45, 0x33, 0x44,
    ]);
    expect(rtp.feedPacket(fuStart, sourceTag: 'TestH264'), isEmpty);
    final h264Units = rtp.feedPacket(fuEnd, sourceTag: 'TestH264');
    expect(h264Units.length, 1);
    expect(h264Units.first.kind, VideoPayloadKind.h264AnnexB);
    expect(h264Units.first.data, [0x00, 0x00, 0x00, 0x01, 0x65, 0x11, 0x22, 0x33, 0x44]);
  });

  test('Bl60xFlowVideoReassembler e LeweiTcpParser extraem frames válidos', () {
    final bl = Bl60xFlowVideoReassembler();
    final pkt0 = Uint8List(56 + 6);
    pkt0[0] = 0x93;
    pkt0[1] = 0x01;
    pkt0[2] = pkt0.length;
    pkt0[4] = 9; // frameId
    pkt0[8] = 6; // bodyLen
    pkt0[12] = 0; // fragIdx
    pkt0[13] = 1; // totalFrags
    pkt0[14] = 60;
    pkt0[16] = 0x80;
    pkt0[17] = 0x02; // width 640
    pkt0[18] = 0xE0;
    pkt0[19] = 0x01; // height 480
    pkt0.setRange(56, 62, [0x11, 0x22, 0x33, 0x44, 0x55, 0x66]);

    final res = bl.feedPacket(pkt0);
    expect(res.recognized, isTrue);
    expect(res.completedJpeg, isNotNull);
    expect(res.completedJpeg!.sublist(0, 2), [0xFF, 0xD8]);
    expect(
      res.completedJpeg!.sublist(res.completedJpeg!.length - 2),
      [0xFF, 0xD9],
    );

    // Lewei TCP frame com cmd=257 e 32B subheader + 6B Annex-B payload
    final lw = LeweiTcpParser();
    final hdr = List<int>.from(L900ProtocolConfig.buildLeweiCmd(257, 0));
    hdr[22] = 38; // bodyLen = 32 + 6
    final body = Uint8List(38);
    body[4] = 6; // frameLen
    body.setRange(32, 38, [0x00, 0x00, 0x00, 0x01, 0x65, 0x99]);
    final units = lw.feed([...hdr, ...body]);
    expect(units.length, 1);
    expect(units.first.kind, VideoPayloadKind.h264AnnexB);
    expect(units.first.data, [0x00, 0x00, 0x00, 0x01, 0x65, 0x99]);
  });

  test('CapturedMediaItem serializa e restaura filePath e frameCount', () {
    final item = CapturedMediaItem(
      id: '100',
      title: 'L900_IMG_1.JPG',
      type: MediaType.photo,
      createdAt: DateTime(2026, 11, 30, 12, 0),
      resolution: '4K',
      filePath: '/tmp/photo_100.jpg',
      frameCount: 1,
    );
    final restored = CapturedMediaItem.fromJson(item.toJson());
    expect(restored.filePath, '/tmp/photo_100.jpg');
    expect(restored.frameCount, 1);
    expect(restored.type, MediaType.photo);
  });

  test('AutoDetect é perfil padrão e LearnedDroneEndpoint persiste em StorageManager', () async {
    SharedPreferences.setMockInitialValues({});
    expect(L900ProtocolConfig.activeProfile, L900ProtocolProfile.autoDetect);
    expect(
      L900ProtocolConfig.autoDetectVideoUdpPorts,
      containsAll([2229, 2224, 6666, 8800, 8888, 8080, 50000, 1234, 7070]),
    );

    final storage = StorageManager();
    final learned = LearnedDroneEndpoint(
      ssid: 'L900-5G-1234',
      droneIp: '192.168.1.1',
      controlPort: 8800,
      videoTransportKey: 'udp_raw_8888',
      videoLabel: 'UDP:8888 Raw JPEG',
      videoPort: 8888,
      updatedAt: DateTime(2026, 11, 30, 14, 0),
    );
    expect(learned.ctpAccessVer, '34');
    expect(learned.ctpFormat, 1);

    await storage.saveLearnedEndpoint(learned);
    final loaded = await storage.loadLearnedEndpoint();
    expect(loaded, isNotNull);
    expect(loaded!.videoPort, 8888);
    expect(loaded.videoTransportKey, 'udp_raw_8888');
    expect(loaded.droneIp, '192.168.1.1');

    await storage.clearLearnedEndpoint();
    expect(await storage.loadLearnedEndpoint(), isNull);
  });

  test('RxDrone JieLi CTP JSON, CommandHub TCP:2222 e GPS init FH< (0x64/0x65)', () {
    expect(L900ProtocolConfig.buildJieliCtpJson(), '{"errno":0}');
    final accessJson = L900ProtocolConfig.buildJieliCtpJson(
      op: 'PUT',
      param: {'type': '0', 'ver': '34'},
    );
    final decoded = jsonDecode(accessJson) as Map<String, dynamic>;
    expect(decoded['errno'], 0);
    expect(decoded['op'], 'PUT');
    expect((decoded['param'] as Map<String, dynamic>)['ver'], '34');

    final legacyCmd = utf8.decode(
      L900ProtocolConfig.buildLegacyJieliFrame(1, 29, '0 1'),
    );
    expect(legacyCmd, 'CTP:0001 0029 0003 0 1');

    final legacyHb = utf8.decode(
      L900ProtocolConfig.buildLegacyJieliFrame(9999, 9993),
    );
    expect(legacyHb, 'CTP:9999 9993 0000 ');

    final gpsInit = L900ProtocolConfig.buildFhCommandPacket(
      L900ProtocolConfig.funcPosiInitGps,
      L900ProtocolConfig.funcDataInitGps,
    );
    expect(gpsInit, [0x46, 0x48, 0x3C, 0x64, 0x01, 0x00, 0x01, 0x64]);
  });

  test('JieLi2224FragmentReassembler trata multi-peças com áudio kind=1 e headers 17B/13B', () {
    Uint8List build20BPiece({
      required int kind,
      required int frameId,
      required int totalLen,
      required int offset,
      required Uint8List payload,
    }) {
      final buf = Uint8List(20 + payload.length);
      final bd = ByteData.sublistView(buf);
      buf[0] = kind;
      bd.setUint16(2, payload.length, Endian.little);
      bd.setUint32(4, frameId, Endian.little);
      bd.setUint32(8, totalLen, Endian.little);
      bd.setUint32(12, offset, Endian.little);
      buf.setRange(20, 20 + payload.length, payload);
      return buf;
    }

    final reassembler = JieLi2224FragmentReassembler();
    final audioPiece = build20BPiece(
      kind: 1,
      frameId: 10,
      totalLen: 8,
      offset: 0,
      payload: Uint8List.fromList([1, 2, 3, 4, 5, 6, 7, 8]),
    );
    final h264Body = Uint8List.fromList([0x65, 0x88, 0x84, 0x21, 0x11]);
    final videoPiece = build20BPiece(
      kind: 3,
      frameId: 11,
      totalLen: h264Body.length,
      offset: 0,
      payload: h264Body,
    );
    final multiDatagram = Uint8List.fromList([...audioPiece, ...videoPiece]);
    final units = reassembler.feedDatagram(
      multiDatagram,
      sourceTagPrefix: 'JieLi UDP:2229',
    );
    expect(units.length, 1);
    expect(units.first.kind, VideoPayloadKind.h264AnnexB);
    expect(units.first.data.sublist(0, 4), [0x00, 0x00, 0x00, 0x01]);
    expect(units.first.data.sublist(4), h264Body);

    // Header legado 17 bytes (`libav_stream.so`) JPEG completo
    final jpeg = Uint8List.fromList([0xFF, 0xD8, 0x11, 0x22, 0xFF, 0xD9]);
    final pkt17 = Uint8List(17 + jpeg.length);
    final bd17 = ByteData.sublistView(pkt17);
    bd17.setUint32(0, 55, Endian.little);
    bd17.setUint32(4, jpeg.length, Endian.little);
    bd17.setUint32(8, 0, Endian.little);
    pkt17[16] = 2;
    pkt17.setRange(17, 17 + jpeg.length, jpeg);
    final out17 = reassembler.feedDatagram(pkt17);
    expect(out17.length, 1);
    expect(out17.first.kind, VideoPayloadKind.jpeg);
    expect(out17.first.data, jpeg);

    // Header legado 13 bytes (`libav_stream.so`) H.264 Annex-B
    final annexB = Uint8List.fromList([0x00, 0x00, 0x00, 0x01, 0x67, 0x42, 0x00]);
    final pkt13 = Uint8List(13 + annexB.length);
    final bd13 = ByteData.sublistView(pkt13);
    bd13.setUint32(0, 56, Endian.little);
    bd13.setUint32(4, annexB.length, Endian.little);
    bd13.setUint32(8, 0, Endian.little);
    pkt13[12] = 3;
    pkt13.setRange(13, 13 + annexB.length, annexB);
    final out13 = reassembler.feedDatagram(pkt13);
    expect(out13.length, 1);
    expect(out13.first.kind, VideoPayloadKind.h264AnnexB);
    expect(out13.first.data, annexB);
  });

  test('JieLiTcpVideoParser e RtpVideoReassembler com PT dinâmico e filtro RTCP', () {
    Uint8List buildTcpFrame(int kind, int seq, List<int> payload) {
      final buf = Uint8List(20 + payload.length);
      final bd = ByteData.sublistView(buf);
      buf[0] = kind;
      bd.setUint32(4, seq, Endian.little);
      bd.setUint32(8, payload.length, Endian.little);
      buf.setRange(20, 20 + payload.length, payload);
      return buf;
    }

    final tcpParser = JieLiTcpVideoParser(transportTag: 'JieLi TCP:2229');
    final fAudio = buildTcpFrame(1, 1, [9, 9, 9, 9]);
    final fJpeg = buildTcpFrame(5, 2, [0xFF, 0xD8, 0xAA, 0xBB, 0xFF, 0xD9]);
    final fH264 = buildTcpFrame(3, 3, [0x00, 0x00, 0x00, 0x01, 0x65, 0x77]);
    final stream = [...fAudio, ...fJpeg, ...fH264];

    final outA = tcpParser.feed(stream.sublist(0, 31));
    expect(outA, isEmpty);
    final outB = tcpParser.feed(stream.sublist(31));
    expect(outB.length, 2);
    expect(outB[0].kind, VideoPayloadKind.jpeg);
    expect(outB[1].kind, VideoPayloadKind.h264AnnexB);

    final rtp = RtpVideoReassembler();
    // RTCP SR (PT=200 & 0x7F = 72) deve ser ignorado
    final rtcp = Uint8List.fromList([
      0x80, 0xC8, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x11, 0x22, 0x33, 0x44,
      0x00, 0x00, 0x00, 0x00,
    ]);
    expect(rtp.feedPacket(rtcp), isEmpty);

    // RTP dinâmico PT=102 com H.264 Single NALU
    final rtp102 = Uint8List.fromList([
      0x80, 0xE6, 0x00, 0x05, 0x00, 0x00, 0x03, 0x00, 0x11, 0x22, 0x33, 0x44,
      0x65, 0x12, 0x34,
    ]);
    final rtpUnits = rtp.feedPacket(rtp102, expectedPayloadType: 102);
    expect(rtpUnits.length, 1);
    expect(rtpUnits.first.kind, VideoPayloadKind.h264AnnexB);
    expect(rtpUnits.first.data, [0x00, 0x00, 0x00, 0x01, 0x65, 0x12, 0x34]);
  });

  test('H264NativeDecoder preserva SPS/PPS/IDR na fila serializada sem descartar bursts', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    const channel = MethodChannel('com.skyfly.l900/video_decoder');
    final recordedCalls = <int>[];
    final firstGate = Completer<void>();

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'decodeAnnexB') {
        final args = call.arguments as Map<dynamic, dynamic>;
        final bytes = args['data'] as Uint8List;
        final nalType = bytes[4] & 0x1F;
        recordedCalls.add(nalType);
        if (recordedCalls.length == 1) {
          await firstGate.future;
        }
        return Uint8List.fromList([0xFF, 0xD8, nalType, 0xFF, 0xD9]);
      }
      return null;
    });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    final decoder = H264NativeDecoder();
    final sps = Uint8List.fromList([0x00, 0x00, 0x00, 0x01, 0x67, 0x42, 0x00]);
    final pps = Uint8List.fromList([0x00, 0x00, 0x00, 0x01, 0x68, 0xCE, 0x3C]);
    final idr = Uint8List.fromList([0x00, 0x00, 0x00, 0x01, 0x65, 0x88, 0x84]);
    final p1 = Uint8List.fromList([0x00, 0x00, 0x00, 0x01, 0x41, 0x9A, 0x01]);
    final p2 = Uint8List.fromList([0x00, 0x00, 0x00, 0x01, 0x41, 0x9A, 0x02]);
    final p3 = Uint8List.fromList([0x00, 0x00, 0x00, 0x01, 0x41, 0x9A, 0x03]);

    final fSps = decoder.decodeAnnexB(sps);
    final fPps = decoder.decodeAnnexB(pps);
    final fIdr = decoder.decodeAnnexB(idr);
    final fP1 = decoder.decodeAnnexB(p1);
    final fP2 = decoder.decodeAnnexB(p2);
    final fP3 = decoder.decodeAnnexB(p3);

    firstGate.complete();
    final results = await Future.wait([fSps, fPps, fIdr, fP1, fP2, fP3]);

    // SPS (7), PPS (8) e IDR (5) são críticos e TODOS devem chegar ao MediaCodec na ordem!
    expect(recordedCalls, [7, 8, 5, 1]);
    expect(results[0], isNotNull);
    expect(results[1], isNotNull);
    expect(results[2], isNotNull);
    // Apenas P-frames excedentes na fila foram descartados para limitar latência
    expect(results[3], isNull);
    expect(results[4], isNull);
    expect(results[5], isNotNull);
    decoder.dispose();
  });

  testWidgets('HomeScreen renderiza em tela larga landscape 850x390 sem overflow e padrão Auto Wi-Fi', (tester) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(850, 390);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    await tester.pumpWidget(const SkyFlyApp());
    expect(find.text('GO FLY'), findsOneWidget);
    expect(find.text('LYZRC L900 PRO'), findsOneWidget);
    expect(find.text('L900 Auto Wi-Fi 5G (Toque p/ Sim)'), findsOneWidget);

    final ctrl = DroneController();
    expect(ctrl.connectionMode, DroneConnectionMode.wifiL900);
    expect(L900ProtocolConfig.droneIp, '192.168.80.1');
    ctrl.dispose();
  });

  test('Protocolo HY 0x68/0x58, WS 0xFFFE, DA 0xA5 e CTP DRONE_DATA decodificam sensores e telemetria real', () {
    // 1) Builder HY `0x68 0x01 0x0D` + `0x68 0x0B 0x08`
    final hyCtrl = L900ProtocolConfig.buildHyControlPacket(
      roll: 0x80,
      pitch: 0x90,
      throttle: 0x80,
      yaw: 0x70,
      flag0: 0x20,
      flag1: 0x04,
    );
    expect(hyCtrl.length, 17);
    expect(hyCtrl[0], 0x68);
    expect(hyCtrl[1], 0x01);
    expect(hyCtrl[2], 0x0D);
    int xorCheck = 0;
    for (int i = 1; i < 16; i++) {
      xorCheck = (xorCheck ^ hyCtrl[i]) & 0xFF;
    }
    expect(hyCtrl[16], xorCheck);

    final hyMode = L900ProtocolConfig.buildHyModePacket(modeR: 1);
    expect(hyMode.length, 12);
    expect(hyMode[0], 0x68);
    expect(hyMode[1], 0x0B);
    expect(hyMode[3], 1);

    // 2) Parser HY `0x58` concatenado: `0x8B` (len 14) + `0x9D` (GPS lat/lon/alt/dist/vel)
    final p8b = Uint8List(18);
    p8b[0] = 0x58;
    p8b[1] = 0x8B;
    p8b[2] = 14;
    // roll=+3.50° (350 = 0x015E -> lo=0x5E, hi=0x01), yaw=125.00° (12500 = 0x30D4)
    p8b[3] = 0x5E;
    p8b[4] = 0x01;
    p8b[5] = 0x00;
    p8b[6] = 0x00;
    p8b[7] = 0xD4;
    p8b[8] = 0x30;
    // S9 (p8b[9]): InsInitOk(S9[7]=1), BaroInitOk(S9[6]=1), MagInitOk(S9[5]=0->FALHA!), GpsInitOk(S9[4]=1)
    // bits MSB->LSB: S9[4]=1(0x08), S9[5]=0, S9[6]=1(0x02), S9[7]=1(0x01) -> 0x0B
    p8b[9] = 0x0B;
    // batVal = 82 = 0b1010010 -> S2[2..7]=101001 (0x29), S[0]=0 -> p8b[11]=0x29, p8b[10]=0x00
    p8b[10] = 0x00;
    p8b[11] = 0x29;
    // p8b[14]: S5[0]=gpsFine(1), S5[1..5]=sats(12 = 0b01100) -> 0x80 | (12<<2) = 0xB0
    p8b[14] = 0xB0;
    // gpsMode=1 (S7[7]=0, S6[0]=1 -> p8b[15]=0x80, p8b[16]=0x00)
    p8b[15] = 0x80;
    p8b[16] = 0x00;

    final p9d = Uint8List(18);
    p9d[0] = 0x58;
    p9d[1] = 0x9D;
    p9d[2] = 14;
    final bd9d = ByteData.sublistView(p9d);
    bd9d.setInt32(3, (-45.88712 * 1e7).round(), Endian.little);
    bd9d.setInt32(7, (-22.57834 * 1e7).round(), Endian.little);
    p9d[11] = 250; // alt = 25.0 m (hi=0, lo=250 -> 250/10)
    p9d[12] = 0;
    p9d[13] = 65; // dist = 65 m
    p9d[14] = 0;
    p9d[15] = 48; // hSpd = 4.8 m/s
    p9d[16] = 15; // vSpd = +1.5 m/s

    final hyCombined = Uint8List.fromList([...p8b, ...p9d]);
    final hyTel = L900TelemetryParser.parseUdp(hyCombined);
    expect(hyTel.hasUpdate, isTrue);
    expect(hyTel.telemetryProtocolName, 'HY 0x58');
    expect(hyTel.rollDeg!, closeTo(3.5, 0.05));
    expect(hyTel.yawDeg!, closeTo(125.0, 0.05));
    expect(hyTel.batteryPercent, 82.0);
    expect(hyTel.satellites, 12);
    expect(hyTel.gpsLocationOk, isTrue);
    expect(hyTel.gpsModeEnabled, isTrue);
    expect(hyTel.imuFailed, isFalse);
    expect(hyTel.baroFailed, isFalse);
    expect(hyTel.magFailed, isTrue);
    expect(hyTel.gpsFailed, isFalse);
    expect(hyTel.altitudeMeters!, closeTo(25.0, 0.1));
    expect(hyTel.distanceToHomeMeters!, closeTo(65.0, 0.1));
    expect(hyTel.horizontalSpeedMs!, closeTo(4.8, 0.1));
    expect(hyTel.latitude!, closeTo(-22.57834, 0.0001));
    expect(hyTel.longitude!, closeTo(-45.88712, 0.0001));

    // 3) Wrap via CTP DRONE_DATA hex
    final ctpFrame = L900ProtocolConfig.buildJieliCtpFrame(
      'DRONE_DATA',
      jsonEncode({
        'op': 'NOTIFY',
        'param': {'data': L900ProtocolConfig.encodeHex(p9d)},
      }),
    );
    final ctpTel = L900TelemetryParser.parseUdp(Uint8List.fromList(ctpFrame));
    expect(ctpTel.hasUpdate, isTrue);
    expect(ctpTel.altitudeMeters!, closeTo(25.0, 0.1));

    // 4) WS 0xFF 0xFE
    final ws = Uint8List(36);
    ws[0] = 0xFF;
    ws[1] = 0xFE;
    ws[3] = 0;
    ws[4] = 0x03; // 780 / 100 = 7.80 V (0x030C)
    ws[5] = 0x0C;
    ws[16] = 11; // 11 sats
    ws[21] = 0x00;
    ws[22] = 180; // 18.0 m
    final wsTel = L900TelemetryParser.parseUdp(ws);
    expect(wsTel.hasUpdate, isTrue);
    expect(wsTel.batteryVoltage!, closeTo(7.80, 0.01));
    expect(wsTel.satellites, 11);
    expect(wsTel.altitudeMeters!, closeTo(18.0, 0.1));
  });

  test('OfflineMapCacheManager calcula tiles multi-zoom e remove apenas tiles exclusivos ao deletar região', () async {
    final tmpDir = await Directory.systemTemp.createTemp('skyfly_tile_test_');
    addTearDown(() async {
      OfflineMapCacheManager.instance.setOverrideRootDirForTest(null);
      if (await tmpDir.exists()) await tmpDir.delete(recursive: true);
    });

    final mgr = OfflineMapCacheManager.instance;
    mgr.setOverrideRootDirForTest(tmpDir);
    await mgr.ensureInitialized();

    final tiles = OfflineMapCacheManager.computeTilesForRadius(
      centerLat: -22.578,
      centerLng: -45.887,
      radiusMeters: 600,
      minZoom: 14,
      maxZoom: 16,
    );
    expect(tiles, isNotEmpty);
    expect(tiles.any((t) => t.z == 14), isTrue);
    expect(tiles.any((t) => t.z == 16), isTrue);

    // Simula duas regiões onde uma compartilha um tile e possui um tile exclusivo
    final sharedTile = File('${tmpDir.path}/satellite/15/12000/18000.tile');
    final exclusiveTile = File('${tmpDir.path}/satellite/15/12000/18001.tile');
    await sharedTile.parent.create(recursive: true);
    await sharedTile.writeAsBytes(List.filled(128, 7));
    await exclusiveTile.writeAsBytes(List.filled(128, 9));

    final indexDir = Directory('${tmpDir.path}/region_tiles');
    await indexDir.create(recursive: true);
    await File('${indexDir.path}/reg_a.json').writeAsString(jsonEncode([
      'satellite/15/12000/18000.tile',
      'satellite/15/12000/18001.tile',
    ]));
    await File('${indexDir.path}/reg_b.json').writeAsString(jsonEncode([
      'satellite/15/12000/18000.tile',
    ]));
    await File('${tmpDir.path}/regions.json').writeAsString(jsonEncode([
      OfflineMapRegion(
        id: 'reg_a',
        name: 'Área A',
        centerLat: -22.578,
        centerLng: -45.887,
        radiusMeters: 600,
        minZoom: 14,
        maxZoom: 16,
        tileCount: 2,
        sizeBytes: 256,
        createdAt: DateTime.now(),
      ).toJson(),
      OfflineMapRegion(
        id: 'reg_b',
        name: 'Área B',
        centerLat: -22.578,
        centerLng: -45.887,
        radiusMeters: 600,
        minZoom: 14,
        maxZoom: 16,
        tileCount: 1,
        sizeBytes: 128,
        createdAt: DateTime.now(),
      ).toJson(),
    ]));

    await mgr.reloadRegions();
    expect(mgr.regions.length, 2);

    await mgr.deleteRegion('reg_a');
    expect(mgr.regions.length, 1);
    expect(mgr.regions.first.id, 'reg_b');
    expect(await exclusiveTile.exists(), isFalse);
    expect(await sharedTile.exists(), isTrue);
  });

  test('StorageManager salva, atualiza, carrega e exclui gravação contínua em JSON único', () async {
    SharedPreferences.setMockInitialValues({});
    final tmpDir = await Directory.systemTemp.createTemp('skyfly_rec_test_');
    addTearDown(() async {
      if (await tmpDir.exists()) await tmpDir.delete(recursive: true);
    });

    final storage = StorageManager()..setOverrideDocsDirForTest(tmpDir);
    final now = DateTime.now();
    final samples = [
      FlightSample.fromTelemetry(
        const DroneTelemetry(
          isConnected: true,
          isMotorsArmed: true,
          latitude: -22.5780,
          longitude: -45.8870,
          altitudeMeters: 12.5,
          distanceToHomeMeters: 18.0,
          batteryPercent: 86.0,
          satellites: 13,
          gpsLocationOk: true,
          telemetryProtocolName: 'HY 0x58',
        ),
        250,
      ),
      FlightSample.fromTelemetry(
        const DroneTelemetry(
          isConnected: true,
          isMotorsArmed: true,
          latitude: -22.5782,
          longitude: -45.8873,
          altitudeMeters: 24.0,
          distanceToHomeMeters: 35.0,
          batteryPercent: 84.0,
          satellites: 14,
          gpsLocationOk: true,
          telemetryProtocolName: 'HY 0x58',
        ),
        1250,
      ),
    ];

    final summary = FlightRecordSummary(
      id: 'flight_100',
      title: 'Voo Teste',
      startedAt: now,
      endedAt: now.add(const Duration(seconds: 12)),
      durationSeconds: 12,
      modeName: 'LYZRC L900 5G',
      protocolName: 'HY 0x58',
      endReason: 'wifi_disconnected',
      maxAltitudeMeters: 24.0,
      maxDistanceMeters: 35.0,
      maxSpeedMs: 4.5,
      minBatteryPercent: 84.0,
      sampleCount: samples.length,
      homeLatitude: -22.5780,
      homeLongitude: -45.8870,
      lastLatitude: -22.5782,
      lastLongitude: -45.8873,
    );

    final saved = await storage.saveFlightRecord(
      FlightRecord(summary: summary, samples: samples),
    );
    expect(saved.filePath, isNotNull);
    expect(await File(saved.filePath!).exists(), isTrue);

    final list = await storage.loadFlightRecords();
    expect(list.length, 1);
    expect(list.first.endReason, 'wifi_disconnected');

    final loaded = await storage.loadFlightRecordFull('flight_100', filePath: saved.filePath);
    expect(loaded, isNotNull);
    expect(loaded!.samples.length, 2);
    expect(loaded.samples.last.altitudeMeters, 24.0);

    await storage.deleteFlightRecord(saved);
    expect(await storage.loadFlightRecords(), isEmpty);
    expect(await File(saved.filePath!).exists(), isFalse);
  });

  testWidgets('ProfileScreen lista gravações de replay e FlightReplayScreen abre controles de vídeo', (tester) async {
    SharedPreferences.setMockInitialValues({});
    late Directory tmpDir;
    late FlightRecordSummary summary;
    await tester.runAsync(() async {
      tmpDir = await Directory.systemTemp.createTemp('skyfly_ui_replay_');
      OfflineMapCacheManager.instance.setOverrideRootDirForTest(tmpDir);
      await OfflineMapCacheManager.instance.ensureInitialized();
      final storage = StorageManager()..setOverrideDocsDirForTest(tmpDir);
      final recFile =
          File('${tmpDir.path}/skyfly_flight_records/flight_ui1.json');
      await recFile.parent.create(recursive: true);
      summary = FlightRecordSummary(
        id: 'ui1',
        title: 'Voo Replay UI',
        startedAt: DateTime(2026, 11, 29, 10, 30),
        endedAt: DateTime(2026, 11, 29, 10, 32),
        durationSeconds: 120,
        modeName: 'LYZRC L900 5G',
        endReason: 'wifi_disconnected',
        maxAltitudeMeters: 22.0,
        maxDistanceMeters: 40.0,
        maxSpeedMs: 5.0,
        minBatteryPercent: 79.0,
        sampleCount: 2,
        homeLatitude: -22.578,
        homeLongitude: -45.887,
        lastLatitude: -22.5782,
        lastLongitude: -45.8872,
        filePath: recFile.path,
      );
      final full = FlightRecord(
        summary: summary,
        samples: [
          FlightSample.fromTelemetry(
            const DroneTelemetry(
                altitudeMeters: 10.0, batteryPercent: 81.0, satellites: 12),
            0,
          ),
          FlightSample.fromTelemetry(
            const DroneTelemetry(
                altitudeMeters: 22.0, batteryPercent: 79.0, satellites: 13),
            2000,
          ),
        ],
      );
      await recFile.writeAsString(jsonEncode(full.toJson()));
      await storage.saveFlightRecord(full);
    });

    addTearDown(() async {
      OfflineMapCacheManager.instance.setOverrideRootDirForTest(null);
      await tester.runAsync(() async {
        if (await tmpDir.exists()) await tmpDir.delete(recursive: true);
      });
    });

    final ctrl = DroneController();
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: ctrl,
        child: MaterialApp(
          home: FlightReplayScreen(summary: summary),
        ),
      ),
    );
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pump();
    expect(find.text('Voo Replay UI'), findsOneWidget);

    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: ctrl,
        child: const MaterialApp(home: ProfileScreen()),
      ),
    );
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.textContaining('Gravações de Voo'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    ctrl.dispose();
  });

  test('FH> e 0x8B não alternam Indoor/GPS por contagem de satélites sem bit de modo', () {
    final fhInit = L900ProtocolConfig.buildFhCommandPacket(
      L900ProtocolConfig.funcPosiInitGps,
      0,
    );
    expect(fhInit[3], L900ProtocolConfig.funcPosiInitGps);
    expect(fhInit[6], 0);

    // Pacote FH> 0x65 (>=30B) com sats=11, gpsLocationOk=true e flagBit1=0 (sem bit de modo)
    final fh65 = Uint8List(36);
    fh65[0] = 0x46;
    fh65[1] = 0x48;
    fh65[2] = 0x3E;
    fh65[3] = 0x65;
    fh65[4] = 24;
    fh65[5] = 0x00;
    fh65[12] = 0x00; // flagBit1 == 0
    fh65[19] = 11; // 11 sats
    fh65[20] = 0x01; // gpsFineBit0
    final pFh = L900TelemetryParser.parseUdp(fh65);
    expect(pFh.hasUpdate, isTrue);
    expect(pFh.satellites, 11);
    expect(pFh.gpsModeEnabled, isNull);

    // Pacote HY 0x58:0x8B (len=11, 14 bytes) com gpsMode=0 e sats=12 -> gpsModeEnabled deve ser null
    final hy8b = Uint8List(14);
    hy8b[0] = 0x58;
    hy8b[1] = 0x8B;
    hy8b[2] = 11;
    // S8 (hy8b[11]) bit 7 (S8[0]=1 -> val 4) e S9 (hy8b[12]) bit 0 (S9[7]=1 -> val 8) -> sats = 12
    hy8b[11] = 0x80;
    hy8b[12] = 0x01;
    hy8b[13] = 0x00; // gpsMode = 0 (não definido)
    final p8b = L900TelemetryParser.parseUdp(hy8b);
    expect(p8b.hasUpdate, isTrue);
    expect(p8b.satellites, 12);
    expect(p8b.gpsModeEnabled, isNull);
  });

  test('OfflineMapCacheManager faz fallback multi-zoom de tile pai e prioriza cache no Wi-Fi do drone', () async {
    final tmpDir = await Directory.systemTemp.createTemp('skyfly_tile_parent_');
    addTearDown(() async {
      OfflineMapCacheManager.instance.setDroneWifiOfflineHint(false);
      OfflineMapCacheManager.instance.setOverrideRootDirForTest(null);
      if (await tmpDir.exists()) await tmpDir.delete(recursive: true);
    });

    final mgr = OfflineMapCacheManager.instance;
    mgr.setOverrideRootDirForTest(tmpDir);
    await mgr.ensureInitialized();
    mgr.setDroneWifiOfflineHint(true);
    expect(mgr.shouldPreferCacheOverNetwork, isTrue);

    // Grava apenas tile pai em zoom 15 (x=100, y=200) -> filhos em z=17 devem resolver sub-região 0.25x0.25
    final parentFile = File('${tmpDir.path}/satellite/15/100/200.tile');
    await parentFile.parent.create(recursive: true);
    await parentFile.writeAsBytes(List.filled(128, 42));

    // Filho em z=17: x = 100*4 + 3 = 403, y = 200*4 + 1 = 801
    final hit = await mgr.lookupCachedTileOrParent('satellite', 17, 403, 801);
    expect(hit, isNotNull);
    expect(hit!.dz, 2);
    expect(hit.subX, 3);
    expect(hit.subY, 1);

    // Cross-layer fallback (ex.: minimapa alternado para mapa de ruas sem baixar camada street)
    final crossHit = await mgr.lookupCachedTileOrParent('street', 15, 100, 200);
    expect(crossHit, isNotNull);
    expect(crossHit!.dz, 0);
  });

  test('VisualBodyTracker detecta corpos, trava alvo, segue em linha reta, freia ao parar e orbita', () {
    final tracker = VisualBodyTracker();
    final t0 = DateTime(2026, 11, 29, 12, 0, 0);

    // 1. Detecta 2 corpos e trava o da direita por pressão longa
    final body1Height = VisualBodyTracker.heightForDistance(10.0);
    final body2Height = VisualBodyTracker.heightForDistance(12.0);
    tracker.updateDetections([
      RawBodyBox(x: 0.20, y: 0.35, w: 0.10, h: body1Height),
      RawBodyBox(x: 0.62, y: 0.35, w: 0.10, h: body2Height),
    ], t0);
    expect(tracker.tracks.length, 2);

    final locked = tracker.lockTargetAtNormalizedPoint(const Offset(0.67, 0.45));
    expect(locked, isNotNull);
    expect(tracker.lockedTargetId, locked!.id);

    // 2. Follow Me em linha reta (roll == 0, yaw alinha ao alvo, pitch avança)
    final gFollow = tracker.computeGuidance(
      mode: VisualTrackMode.followStraight,
      targetDistanceMeters: 5.0,
      now: t0.add(const Duration(milliseconds: 120)),
    );
    expect(gFollow.command.roll, 0.0);
    expect(gFollow.command.yaw, greaterThan(0.0));
    expect(gFollow.command.pitch, greaterThan(0.0));
    expect(gFollow.isBraking, isFalse);

    // 3. Alvo para e drone se aproxima em sequência -> deve ativar FREIO (pitch negativo, isBraking=true)
    for (int step = 1; step <= 4; step++) {
      final d = 7.0 - step * 0.75; // 6.25 -> 5.50 -> 4.75 -> 4.00m
      tracker.updateDetections([
        RawBodyBox(
          x: 0.44,
          y: 0.30,
          w: 0.12,
          h: VisualBodyTracker.heightForDistance(d),
        ),
      ], t0.add(Duration(milliseconds: 120 + step * 110)));
      tracker.computeGuidance(
        mode: VisualTrackMode.followStraight,
        targetDistanceMeters: 5.0,
        now: t0.add(Duration(milliseconds: 120 + step * 110)),
      );
    }

    final gBrake = tracker.computeGuidance(
      mode: VisualTrackMode.followStraight,
      targetDistanceMeters: 5.0,
      now: t0.add(const Duration(milliseconds: 620)),
    );
    // Alvo "parado" e drone fechando: recua para manter a distância (ré),
    // sem avançar contra o alvo.
    expect(gBrake.command.pitch, lessThan(0.0));
    expect(gBrake.isBackingUp, isTrue);

    // 4. Órbita visual gera movimento tangencial (roll != 0) mantendo altitude travada
    final gOrbit = tracker.computeGuidance(
      mode: VisualTrackMode.orbit,
      targetDistanceMeters: 7.0,
      orbitSpeedMs: 3.5,
      orbitClockwise: true,
      now: t0.add(const Duration(milliseconds: 720)),
    );
    expect(gOrbit.command.roll, greaterThan(0.15));
    expect(gFollow.command.throttle, 0.0);
    expect(gOrbit.command.throttle, 0.0);
  });

  test('VisualBodyTracker detecta carros, trava via assinatura facial e mantém altitude', () {
    final tracker = VisualBodyTracker();
    final t0 = DateTime(2026, 11, 30, 14, 0, 0);
    const sigUser = [0.44, 0.31, 0.82, 0.80, 0.62, 0.50, 0.15, 0.65, 0.90, 0.18, 0.22, 0.35];
    const sigOther = [0.22, 0.18, 0.55, 0.25, 0.20, 0.18, 0.92, 0.10, 0.12, 0.08, 0.10, 0.12];

    final list1 = tracker.updateDetections([
      const RawBodyBox(
        x: 0.42,
        y: 0.28,
        w: 0.12,
        h: 0.32,
        category: TrackTargetCategory.person,
        faceSignature: sigUser,
        hasFace: true,
        faceRect: Rect.fromLTWH(0.45, 0.30, 0.06, 0.06),
      ),
      const RawBodyBox(
        x: 0.72,
        y: 0.45,
        w: 0.20,
        h: 0.18,
        category: TrackTargetCategory.car,
        hasFace: false,
      ),
    ], t0);
    expect(list1.length, 2);
    expect(list1.any((b) => b.category == TrackTargetCategory.car), isTrue);

    final personId = list1.firstWhere((b) => b.category == TrackTargetCategory.person).id;
    tracker.lockTargetById(personId);
    expect(tracker.lockedTarget?.hasFace, isTrue);

    // Outra pessoa com assinatura facial diferente passa perto; usuário reaparece deslocado
    final list2 = tracker.updateDetections([
      const RawBodyBox(
        x: 0.44,
        y: 0.28,
        w: 0.12,
        h: 0.32,
        category: TrackTargetCategory.person,
        faceSignature: sigOther,
        hasFace: true,
      ),
      const RawBodyBox(
        x: 0.58,
        y: 0.29,
        w: 0.12,
        h: 0.32,
        category: TrackTargetCategory.person,
        faceSignature: sigUser,
        hasFace: true,
      ),
    ], t0.add(const Duration(milliseconds: 220)));

    expect(tracker.lockedTargetId, personId);
    final trackedUser = list2.firstWhere((b) => b.id == personId);
    expect(trackedUser.centerX, greaterThan(0.50));

    // Mesmo selecionado e seguindo um carro, throttle permanece 0.0 (altura mantida)
    final carId = list1.firstWhere((b) => b.category == TrackTargetCategory.car).id;
    tracker.updateDetections([
      const RawBodyBox(
        x: 0.72,
        y: 0.45,
        w: 0.20,
        h: 0.18,
        category: TrackTargetCategory.car,
      ),
    ], t0.add(const Duration(milliseconds: 300)));
    tracker.lockTargetById(carId);
    final carGuide = tracker.computeGuidance(
      mode: VisualTrackMode.followStraight,
      targetDistanceMeters: 5.0,
      now: t0.add(const Duration(milliseconds: 400)),
    );
    expect(carGuide.targetVisible, isTrue);
    expect(carGuide.command.throttle, 0.0);
  });

  test('SmartBatteryRTHManager calcula retorno pela distância D e aciona Auto-RTH automático', () {
    final mgr = SmartBatteryRTHManager();
    const settings = FlightSettings(
      autoRthAltitudeMeters: 45.0,
      rthReturnSpeedMs: 5.0,
      rthSafetyMarginPercent: 10.0,
      criticalBatteryPercent: 10.0,
    );
    // 400m de distância, 40m de altitude -> precisa de reserva proporcional à distância D
    final snapMid = mgr.evaluate(
      telemetry: const DroneTelemetry(
        batteryPercent: 80.0,
        batteryVoltage: 7.95,
        distanceToHomeMeters: 400.0,
        altitudeMeters: 40.0,
        isMotorsArmed: true,
        flightState: DroneFlightState.inFlight,
      ),
      settings: settings,
    );
    expect(snapMid.requiredRthBatteryPercent, greaterThan(22.0));
    expect(snapMid.alertLevel, SmartBatteryAlertLevel.normal);

    // Quando bateria cai para <= requiredRthBatteryPercent -> criticalAutoRth
    final snapLow = mgr.evaluate(
      telemetry: const DroneTelemetry(
        batteryPercent: 22.0,
        batteryVoltage: 7.25,
        distanceToHomeMeters: 450.0,
        altitudeMeters: 40.0,
        isMotorsArmed: true,
        flightState: DroneFlightState.inFlight,
      ),
      settings: settings,
    );
    expect(snapLow.alertLevel, SmartBatteryAlertLevel.criticalAutoRth);
  });

  testWidgets('FlightHudScreen exibe barra de Follow/Órbita com Iniciar e Parar', (tester) async {
    SharedPreferences.setMockInitialValues({});
    late Directory tmpDir;
    late DroneController ctrl;
    await tester.runAsync(() async {
      tmpDir = await Directory.systemTemp.createTemp('skyfly_hud_test_');
      OfflineMapCacheManager.instance.setOverrideRootDirForTest(tmpDir);
      await OfflineMapCacheManager.instance.ensureInitialized();
      ctrl = DroneController();
      await ctrl.setConnectionMode(DroneConnectionMode.simulator);
      await ctrl.connect();
    });
    await tester.binding.setSurfaceSize(const Size(850, 390));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
      OfflineMapCacheManager.instance.setOverrideRootDirForTest(null);
      await tester.runAsync(() async {
        if (await tmpDir.exists()) await tmpDir.delete(recursive: true);
      });
    });

    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: ctrl,
        child: const MaterialApp(home: FlightHudScreen()),
      ),
    );
    // Avança tempo suficiente para o simulador gerar corpos humanos
    await tester.pump(const Duration(milliseconds: 300));
    expect(ctrl.detectedBodies, isNotEmpty);

    // Trava o primeiro corpo em vermelho -> botão Iniciar aparece
    ctrl.lockBodyById(ctrl.detectedBodies.first.id);
    await tester.pump();
    expect(find.text('Iniciar'), findsOneWidget);
    expect(find.text('Órbita'), findsOneWidget);

    // Toca em Iniciar -> alterna para Parar
    await tester.tap(find.text('Iniciar'));
    await tester.pump(const Duration(milliseconds: 80));
    expect(ctrl.visualTrackingRunning, isTrue);
    expect(find.text('Parar'), findsOneWidget);

    // Durante o Follow, o HUD avisa em texto o que o drone está fazendo
    // (faixa fina + log) e o controller mantém o histórico de ações.
    await tester.pump(const Duration(milliseconds: 400));
    expect(
      find.byWidgetPredicate(
        (w) => w.runtimeType.toString() == 'FollowStatusStrip',
      ),
      findsOneWidget,
    );
    // (o control loop roda em tempo real dentro do runAsync)
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 900));
    });
    await tester.pump(const Duration(milliseconds: 100));
    expect(ctrl.followLog.entries, isNotEmpty);
    expect(ctrl.followStatusText, isNotEmpty);

    // Abre o painel completo do log pelo ícone de lista
    await tester.tap(find.byIcon(Icons.list_alt).first);
    await tester.pump(const Duration(milliseconds: 120));
    expect(find.text('Follow Me — o que estou fazendo'), findsOneWidget);
    expect(find.text('LOG DO SEGUIMENTO'), findsOneWidget);
    expect(find.textContaining('registros'), findsWidgets);

    // Toca em Parar -> retorna ao voo manual normal
    await tester.tap(find.byIcon(Icons.close).last);
    await tester.pump(const Duration(milliseconds: 80));
    await tester.tap(find.text('Parar'));
    await tester.pump(const Duration(milliseconds: 80));
    expect(ctrl.visualTrackingRunning, isFalse);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await tester.runAsync(() async {
      await ctrl.disconnect();
    });
    ctrl.dispose();
  });

  testWidgets('HUD: pílula GEO não cobre o botão de captura e joysticks cabem na tela',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    late Directory tmpDir;
    late DroneController ctrl;
    await tester.runAsync(() async {
      tmpDir = await Directory.systemTemp.createTemp('skyfly_hud_layout_');
      OfflineMapCacheManager.instance.setOverrideRootDirForTest(tmpDir);
      ctrl = DroneController();
      await ctrl.setConnectionMode(DroneConnectionMode.simulator);
    });
    await tester.binding.setSurfaceSize(const Size(800, 360));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
      OfflineMapCacheManager.instance.setOverrideRootDirForTest(null);
      await tester.runAsync(() async {
        if (await tmpDir.exists()) await tmpDir.delete(recursive: true);
      });
    });

    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: ctrl,
        child: const MaterialApp(home: FlightHudScreen()),
      ),
    );
    await tester.pump(const Duration(milliseconds: 120));

    // Joysticks virtuais visíveis por padrão: precisam caber sem overflow.
    expect(find.byType(DualVirtualJoysticks), findsOneWidget);
    expect(tester.takeException(), isNull);

    // A pílula GEO fica no rodapé central, longe da coluna direita de captura.
    final pill = find.byType(GeoZoneStatusPill);
    expect(pill, findsOneWidget);
    final pillRect = tester.getRect(pill);
    expect(pillRect.right, lessThan(800 - 120)); // não entra na coluna direita
    expect(pillRect.center.dx, closeTo(400, 40)); // centralizada no rodapé

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    ctrl.dispose();
  });

  test('Mídia salva (foto e vídeo) sobrevive ao fechar/reabrir o app e à perda de SharedPreferences', () async {
    SharedPreferences.setMockInitialValues({});
    final tmpDir = await Directory.systemTemp.createTemp('skyfly_media_persist_');
    try {
      final ctrl1 = DroneController(overrideStorageDirForTest: tmpDir);
      await ctrl1.setConnectionMode(DroneConnectionMode.simulator);
      await ctrl1.capturePhoto();
      await ctrl1.toggleRecording();
      await Future.delayed(const Duration(milliseconds: 30));
      await ctrl1.toggleRecording();

      final savedIds = ctrl1.mediaItems
          .where((m) => !m.id.startsWith('demo_'))
          .map((m) => m.id)
          .toList();
      expect(savedIds.length, 2);
      final photoItem = ctrl1.mediaItems.firstWhere((m) => m.type == MediaType.photo);
      final videoItem = ctrl1.mediaItems.firstWhere((m) => m.type == MediaType.video);
      expect(photoItem.filePath, isNotNull);
      expect(File(photoItem.filePath!).existsSync(), isTrue);
      expect(videoItem.filePath, isNotNull);
      expect(Directory(videoItem.filePath!).existsSync(), isTrue);
      ctrl1.dispose();

      // Simula fechar e reabrir o app — inclusive limpando SharedPreferences
      // (pior caso: NSUserDefaults não sincronizou ou container mudou)
      SharedPreferences.setMockInitialValues({});
      final ctrl2 = DroneController(overrideStorageDirForTest: tmpDir);
      await ctrl2.refreshMediaAlbum();

      for (final id in savedIds) {
        expect(ctrl2.mediaItems.any((m) => m.id == id), isTrue);
      }
      final reloadedPhoto = ctrl2.mediaItems.firstWhere((m) => m.id == photoItem.id);
      final reloadedVideo = ctrl2.mediaItems.firstWhere((m) => m.id == videoItem.id);
      expect(File(reloadedPhoto.filePath!).existsSync(), isTrue);
      expect(Directory(reloadedVideo.filePath!).existsSync(), isTrue);
      ctrl2.dispose();
    } finally {
      if (await tmpDir.exists()) {
        await tmpDir.delete(recursive: true);
      }
    }
  });

  testWidgets('HUD permite remover linhas da grade e contornos verdes e persiste ao reabrir', (tester) async {
    SharedPreferences.setMockInitialValues({});
    late Directory tmpDir;
    late DroneController ctrl;
    await tester.runAsync(() async {
      tmpDir = await Directory.systemTemp.createTemp('skyfly_lines_test_');
      OfflineMapCacheManager.instance.setOverrideRootDirForTest(tmpDir);
      await OfflineMapCacheManager.instance.ensureInitialized();
      ctrl = DroneController(overrideStorageDirForTest: tmpDir);
      await ctrl.setConnectionMode(DroneConnectionMode.simulator);
      await ctrl.connect();
    });
    await tester.binding.setSurfaceSize(const Size(850, 390));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
      OfflineMapCacheManager.instance.setOverrideRootDirForTest(null);
      await tester.runAsync(() async {
        if (await tmpDir.exists()) await tmpDir.delete(recursive: true);
      });
    });

    // Padrão limpo: linhas da grade desligadas por padrão
    expect(ctrl.settings.showGridlines, isFalse);

    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: ctrl,
        child: const MaterialApp(home: FlightHudScreen()),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));

    // Botão rápido de grade no HUD alterna mostrar/ocultar
    expect(find.byIcon(Icons.grid_off), findsOneWidget);
    await tester.tap(find.byIcon(Icons.grid_off));
    await tester.pump();
    expect(ctrl.settings.showGridlines, isTrue);
    expect(find.byIcon(Icons.grid_on), findsOneWidget);

    await tester.tap(find.byIcon(Icons.grid_on));
    await tester.pump();
    expect(ctrl.settings.showGridlines, isFalse);

    // Botão "Ocultar" na pílula verde desativa os contornos de detecção
    expect(find.text('Ocultar'), findsOneWidget);
    await tester.tap(find.text('Ocultar'));
    await tester.pump();
    expect(ctrl.bodyDetectionEnabled, isFalse);
    expect(ctrl.detectedBodies, isEmpty);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await tester.runAsync(() async {
      await ctrl.disconnect();
    });
    ctrl.dispose();

    // Nova instância do controlador carrega a preferência salva
    late DroneController ctrl2;
    await tester.runAsync(() async {
      ctrl2 = DroneController(overrideStorageDirForTest: tmpDir);
      await ctrl2.refreshMediaAlbum();
    });
    expect(ctrl2.settings.showGridlines, isFalse);
    expect(ctrl2.bodyDetectionEnabled, isFalse);
    ctrl2.dispose();
  });

  test('VisualBodyTracker Follow Me a 4m e 2m não recua com ruído e avança vencendo zona morta', () {
    final tracker = VisualBodyTracker();
    var now = DateTime(2026, 11, 29, 12, 0, 0);

    // 1. Trava alvo em 4.2m -> avança quando se afasta para 6.8m
    tracker.updateDetections([
      RawBodyBox(
        x: 0.44,
        y: 0.25,
        w: 0.12,
        h: VisualBodyTracker.heightForDistance(4.2),
        confidence: 0.92,
      ),
    ], now);
    final locked4 = tracker.lockTargetAtNormalizedPoint(const Offset(0.50, 0.40));
    expect(locked4, isNotNull);

    for (int i = 0; i < 3; i++) {
      now = now.add(const Duration(milliseconds: 220));
      tracker.updateDetections([
        RawBodyBox(
          x: 0.46,
          y: 0.30,
          w: 0.08,
          h: VisualBodyTracker.heightForDistance(6.8),
          confidence: 0.92,
        ),
      ], now);
    }
    final advance4m = tracker.computeGuidance(
      mode: VisualTrackMode.followStraight,
      targetDistanceMeters: 4.0,
      now: now,
    );
    expect(advance4m.targetVisible, isTrue);
    expect(advance4m.isBraking, isFalse);
    expect(advance4m.command.pitch, greaterThan(0.16));
    expect(advance4m.command.roll, 0.0);
    expect(advance4m.command.throttle, 0.0);

    // 2. Oscilações pequenas em torno de 4.0m não geram recuo
    final trackerNoise = VisualBodyTracker();
    var tNoise = DateTime(2026, 11, 29, 12, 2, 0);
    trackerNoise.updateDetections([
      RawBodyBox(
        x: 0.44,
        y: 0.25,
        w: 0.12,
        h: VisualBodyTracker.heightForDistance(4.0),
        confidence: 0.92,
      ),
    ], tNoise);
    trackerNoise.lockTargetAtNormalizedPoint(const Offset(0.50, 0.40));
    for (int i = 0; i < 6; i++) {
      tNoise = tNoise.add(const Duration(milliseconds: 120));
      final d = i.isEven ? 4.15 : 3.85;
      trackerNoise.updateDetections([
        RawBodyBox(
          x: 0.44,
          y: 0.25,
          w: 0.12,
          h: VisualBodyTracker.heightForDistance(d),
          confidence: 0.92,
        ),
      ], tNoise);
      final g = trackerNoise.computeGuidance(
        mode: VisualTrackMode.followStraight,
        targetDistanceMeters: 4.0,
        now: tNoise,
      );
      expect(g.command.pitch, greaterThanOrEqualTo(0.0));
    }

    // 3. Follow Me a 2m: vence zona morta para frente e freia se aproximar rápido
    final tracker2 = VisualBodyTracker();
    var t2 = DateTime(2026, 11, 29, 12, 5, 0);
    tracker2.updateDetections([
      RawBodyBox(
        x: 0.42,
        y: 0.16,
        w: 0.16,
        h: VisualBodyTracker.heightForDistance(2.0),
        confidence: 0.93,
      ),
    ], t2);
    tracker2.lockTargetAtNormalizedPoint(const Offset(0.50, 0.45));

    // Pessoa se afasta para 3.6m
    for (int i = 0; i < 4; i++) {
      t2 = t2.add(const Duration(milliseconds: 220));
      tracker2.updateDetections([
        RawBodyBox(
          x: 0.44,
          y: 0.24,
          w: 0.12,
          h: VisualBodyTracker.heightForDistance(3.6),
          confidence: 0.93,
        ),
      ], t2);
    }
    final advance2m = tracker2.computeGuidance(
      mode: VisualTrackMode.followStraight,
      targetDistanceMeters: 2.0,
      now: t2,
    );
    expect(advance2m.targetVisible, isTrue);
    expect(advance2m.isBraking, isFalse);
    expect(advance2m.command.pitch, greaterThanOrEqualTo(0.18));

    // Aproxima rapidamente de 3.2m -> 1.1m -> proteção anticolisão freia (pitch < 0)
    for (int i = 0; i < 4; i++) {
      t2 = t2.add(const Duration(milliseconds: 140));
      final d = 3.2 - i * 0.7;
      tracker2.updateDetections([
        RawBodyBox(
          x: 0.34,
          y: 0.05,
          w: 0.32,
          h: VisualBodyTracker.heightForDistance(d),
          confidence: 0.95,
        ),
      ], t2);
      tracker2.computeGuidance(
        mode: VisualTrackMode.followStraight,
        targetDistanceMeters: 2.0,
        now: t2,
      );
    }
    final brake2m = tracker2.computeGuidance(
      mode: VisualTrackMode.followStraight,
      targetDistanceMeters: 2.0,
      now: t2.add(const Duration(milliseconds: 80)),
    );
    // Ou freio de proteção, ou ré para reabrir a distância — nunca avança.
    expect(brake2m.command.pitch, lessThan(0.0));
    expect(brake2m.isBraking || brake2m.isBackingUp, isTrue);
  });

  test('Follow Me: ré tem ciclo de segurança (5s de ré / 3s parado)', () {
    final tracker = VisualBodyTracker();
    var now = DateTime(2026, 11, 29, 15, 0, 0);
    tracker.updateDetections([
      RawBodyBox(
        x: 0.46,
        y: 0.25,
        w: 0.10,
        h: VisualBodyTracker.heightForDistance(4.0),
        confidence: 0.92,
      ),
    ], now);
    tracker.lockTargetAtNormalizedPoint(const Offset(0.50, 0.40));

    // Alvo colado vindo continuamente por 14 s (2 m abaixo do ajuste).
    var pausedSamples = 0;
    for (int i = 0; i < 70; i++) {
      now = now.add(const Duration(milliseconds: 200));
      tracker.updateDetections([
        RawBodyBox(
          x: 0.46,
          y: 0.25,
          w: 0.12,
          h: VisualBodyTracker.heightForDistance(2.0),
          confidence: 0.92,
        ),
      ], now);
      final step = tracker.computeGuidance(
        mode: VisualTrackMode.followStraight,
        targetDistanceMeters: 4.0,
        now: now,
      );
      if (!step.isBackingUp && step.command.pitch >= 0) pausedSamples++;
    }
    // O ciclo de segurança obriga pausas na ré (nunca recua sem parar).
    expect(pausedSamples, greaterThan(0));
  });

  test('Follow Me: pessoa mantendo a distância faz o drone só girar no eixo (sem ré/avanço)', () {
    final tracker = VisualBodyTracker();
    var now = DateTime(2026, 11, 29, 14, 0, 0);
    const setpoint = 4.0;

    tracker.updateDetections([
      RawBodyBox(
        x: 0.45,
        y: 0.25,
        w: 0.10,
        h: VisualBodyTracker.heightForDistance(setpoint),
        confidence: 0.92,
      ),
    ], now);
    tracker.lockTargetAtNormalizedPoint(const Offset(0.50, 0.40));

    // Pessoa se desloca lateralmente (esquerda -> direita) a 4.0 m constantes,
    // com ±3% de ruído de estimativa de distância.
    for (int i = 1; i <= 8; i++) {
      final cx = 0.50 + 0.055 * i;
      final d = i.isEven ? setpoint * 1.03 : setpoint * 0.97;
      now = now.add(const Duration(milliseconds: 200));
      tracker.updateDetections([
        RawBodyBox(
          x: (cx - 0.05).clamp(0.0, 0.90),
          y: 0.25,
          w: 0.10,
          h: VisualBodyTracker.heightForDistance(d),
          confidence: 0.92,
        ),
      ], now);
      final g = tracker.computeGuidance(
        mode: VisualTrackMode.followStraight,
        targetDistanceMeters: setpoint,
        now: now,
      );
      // Distância preservada: NADA de ré nem avanço.
      expect(g.command.pitch, 0.0);
      expect(g.isBackingUp, isFalse);
      expect(g.isBraking, isFalse);
      // Continua enquadrando a pessoa no centro (giro no eixo), exceto dentro
      // da mira central de 3% onde o drone não gira para não tremer.
      if (i >= 3) {
        expect(g.command.yaw, greaterThan(0.0));
      }
      expect(g.command.throttle, 0.0);
      expect(g.command.roll, 0.0);
    }
  });

  test('Follow Me: pessoa vindo na direção do drone faz o drone dar ré mantendo ela no centro', () {
    final tracker = VisualBodyTracker();
    var now = DateTime(2026, 11, 29, 14, 30, 0);

    tracker.updateDetections([
      RawBodyBox(
        x: 0.46,
        y: 0.25,
        w: 0.10,
        h: VisualBodyTracker.heightForDistance(4.0),
        confidence: 0.92,
      ),
    ], now);
    tracker.lockTargetAtNormalizedPoint(const Offset(0.50, 0.40));

    // Pessoa caminha em direção ao drone: 3.8 -> 2.6 m (e um pouco à direita).
    final steps = [3.8, 3.4, 3.0, 2.7, 2.6];
    VisualTrackGuidance? last;
    for (final d in steps) {
      now = now.add(const Duration(milliseconds: 200));
      tracker.updateDetections([
        RawBodyBox(
          x: 0.47,
          y: 0.25,
          w: 0.11,
          h: VisualBodyTracker.heightForDistance(d),
          confidence: 0.92,
        ),
      ], now);
      last = tracker.computeGuidance(
        mode: VisualTrackMode.followStraight,
        targetDistanceMeters: 4.0,
        now: now,
      );
    }

    expect(last, isNotNull);
    expect(last!.command.pitch, lessThan(0.0)); // ré
    expect(last.isBackingUp, isTrue);
    expect(last.command.throttle, 0.0); // altitude travada
    // Ré nunca reclama freio de colisão: são ações diferentes.
    expect(last.isBraking, isFalse);
    // Continua centralizando a pessoa (giro no eixo durante a ré).
    expect(last.command.yaw, 0.0); // alvo praticamente no centro (dentro de 3%)
    expect(last.statusLabel, contains('ré'));
  });

  testWidgets(
      'Registros de voo mantêm modo GPS e gravam altitude, STS e vento mesmo após reiniciar',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    late Directory tmpDir;
    late DroneController ctrl;
    await tester.runAsync(() async {
      tmpDir = await Directory.systemTemp.createTemp('skyfly_gps_rec_');
      OfflineMapCacheManager.instance.setOverrideRootDirForTest(tmpDir);
      ctrl = DroneController(overrideStorageDirForTest: tmpDir);
      await ctrl.refreshMediaAlbum();
    });

    addTearDown(() async {
      OfflineMapCacheManager.instance.setOverrideRootDirForTest(null);
      await tester.runAsync(() async {
        if (await tmpDir.exists()) await tmpDir.delete(recursive: true);
      });
    });

    // 1. Adapter L900 promove GPS quando há fix válido (FH> 0x65 sats=14 + fineBit), respeitando override Indoor manual
    final adapter = L900UdpAdapter();
    final fh65 = Uint8List(36);
    fh65[0] = 0x46;
    fh65[1] = 0x48;
    fh65[2] = 0x3E;
    fh65[3] = 0x65;
    fh65[4] = 24;
    fh65[12] = 0x00; // flagBit1 == 0 (sem bit explícito de modo)
    fh65[19] = 14; // 14 sats
    fh65[20] = 0x01; // gpsFineBit0 == 1
    final tPromoted = adapter.ingestRawTelemetryForTest(fh65);
    expect(tPromoted.gpsModeEnabled, isTrue);
    expect(tPromoted.flightModeLabel, 'GPS');

    await tester.runAsync(() => adapter.setGpsMode(false));
    final tIndoor = adapter.ingestRawTelemetryForTest(fh65);
    expect(tIndoor.gpsModeEnabled, isFalse);
    expect(tIndoor.flightModeLabel, 'Indoor');
    adapter.dispose();

    // 2. Grava amostra com GPS ativo, altitude 24.5m, 15 satélites e vento estimado
    await tester.runAsync(() async {
      await ctrl.recordTelemetrySnapshotForTest(
        const DroneTelemetry(
          isConnected: true,
          isMotorsArmed: true,
          gpsModeEnabled: true,
          flightModeLabel: 'GPS',
          satellites: 15,
          altitudeMeters: 24.5,
          distanceToHomeMeters: 48.0,
          horizontalSpeedMs: 1.8,
          verticalSpeedMs: 0.8,
          batteryPercent: 78.0,
          pitchDeg: 14.0,
          rollDeg: 6.0,
          latitude: -22.5781,
          longitude: -45.8872,
          homeLatitude: -22.5780,
          homeLongitude: -45.8870,
          telemetryProtocolName: 'FH>',
        ),
      );
      await ctrl.disconnect();
    });
    ctrl.dispose();

    // 3. Mesmo perdendo SharedPreferences, StorageManager recupera JSON do disco com GPS + STS + Vento
    SharedPreferences.setMockInitialValues({});
    late List<FlightRecordSummary> recovered;
    await tester.runAsync(() async {
      final storage = StorageManager()..setOverrideDocsDirForTest(tmpDir);
      recovered = await storage.loadFlightRecords();
    });
    expect(recovered.length, 1);
    final rec = recovered.first;
    expect(rec.resolvedEnvironmentLabel, 'GPS');
    expect(rec.maxAltitudeMeters, closeTo(24.5, 0.1));
    expect(rec.maxSatellites, 15);
    expect(rec.maxWindMs, greaterThan(0.0));

    // 4. Novo controlador carrega e renderiza ProfileScreen + FlightReplayScreen corretamente
    late DroneController ctrlView;
    await tester.runAsync(() async {
      ctrlView = DroneController(overrideStorageDirForTest: tmpDir);
      await ctrlView.refreshMediaAlbum();
    });
    expect(ctrlView.flightRecords.length, 1);
    final summary = ctrlView.flightRecords.first;

    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: ctrlView,
        child: MaterialApp(key: UniqueKey(), home: const ProfileScreen()),
      ),
    );
    await tester.pump(const Duration(milliseconds: 60));
    expect(find.text('GPS'), findsWidgets);
    expect(find.textContaining('Alt Máx: 24.5m'), findsOneWidget);
    expect(find.textContaining('STS: 15 sats'), findsOneWidget);
    expect(find.textContaining('Vento:'), findsOneWidget);

    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: ctrlView,
        child: MaterialApp(
          key: UniqueKey(),
          home: FlightReplayScreen(summary: summary),
        ),
      ),
    );
    for (int i = 0; i < 8; i++) {
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 30));
      });
      await tester.pump();
    }
    expect(find.textContaining('STS Máx 15'), findsOneWidget);
    expect(find.textContaining('Vento Máx'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    ctrlView.dispose();
  });

  test('AnimatedGifEncoder gera GIF89a animado válido para clipes exportados', () {
    const w = 16, h = 12;
    final frames = <Uint8List>[];
    for (int f = 0; f < 3; f++) {
      final data = Uint8List(w * h * 4);
      for (int i = 0; i < w * h; i++) {
        data[i * 4] = (i * 7 + f * 40) % 256;
        data[i * 4 + 1] = (i * 3) % 256;
        data[i * 4 + 2] = (f * 80) % 256;
        data[i * 4 + 3] = 255;
      }
      frames.add(data);
    }
    final gif = AnimatedGifEncoder.encode(
      frames: frames,
      width: w,
      height: h,
      delayCentiseconds: 8,
    );
    expect(utf8.decode(gif.sublist(0, 6)), 'GIF89a');
    expect(gif.last, 0x3B); // trailer
    expect(gif.length, greaterThan(200));
    // Dimensões no Logical Screen Descriptor (little endian).
    expect(gif[6] | (gif[7] << 8), w);
    expect(gif[8] | (gif[9] << 8), h);
    // Netscape loop + pelo menos 3 blocos de imagem (0x2C).
    final imageBlocks =
        List<int>.generate(gif.length, (i) => gif[i]).where((b) => b == 0x2C).length;
    expect(imageBlocks, greaterThanOrEqualTo(3));
  });

  test('GeoZone calcula entrada/saída com histerese e distância até a borda', () {
    final center = GeoZone(
      id: 'z1',
      name: 'Aeródromo Teste',
      kind: GeoZoneKind.restricted,
      centerLat: -22.0,
      centerLng: -45.0,
      radiusMeters: 3000,
      fetchedAt: DateTime(2026, 1, 1),
    );
    expect(center.contains(-22.0, -45.0), isTrue);
    // ~1 km ao norte: ainda dentro.
    expect(center.contains(-21.991, -45.0), isTrue);
    // ~10 km ao norte: fora, com margem positiva.
    final d = center.distanceToEdgeMeters(-21.91, -45.0);
    expect(d, greaterThan(1000));
    final json = center.toJson();
    final restored = GeoZone.fromJson(json);
    expect(restored.name, 'Aeródromo Teste');
    expect(restored.kind, GeoZoneKind.restricted);
    expect(restored.radiusMeters, 3000);
  });

  test('FlightSafetyMonitor avisa zona GEO, vento forte e bateria de RTH sem acionar retorno', () {
    final monitor = FlightSafetyMonitor();
    const settings = FlightSettings(
      autoRthAltitudeMeters: 30,
      rthReturnSpeedMs: 6,
      criticalBatteryPercent: 20,
      maxAltitudeMeters: 120,
      maxDistanceMeters: 500,
    );
    final zone = GeoZone(
      id: 'geo1',
      name: 'Zona Restrita Teste',
      kind: GeoZoneKind.restricted,
      centerLat: -22.0,
      centerLng: -45.0,
      radiusMeters: 2000,
      fetchedAt: DateTime(2026, 1, 1),
    );

    const telemetryInZone = DroneTelemetry(
      isConnected: true,
      isMotorsArmed: true,
      gpsModeEnabled: true,
      satellites: 12,
      altitudeMeters: 25,
      distanceToHomeMeters: 120,
      batteryPercent: 74,
      batteryVoltage: 7.9,
      latitude: -22.0,
      longitude: -45.0,
      pitchDeg: 26.0, // inclinação excessiva => vento forte estimado
      rollDeg: 4.0,
      horizontalSpeedMs: 1.0,
      homeLatitude: -22.01,
      homeLongitude: -45.0,
    );

    final eval = monitor.evaluate(
      telemetry: telemetryInZone,
      settings: settings,
      battery: const SmartBatteryRthSnapshot(
        currentBatteryPercent: 74,
        currentVoltage: 7.9,
        requiredRthBatteryPercent: 18,
        estimatedReturnSeconds: 90,
        alertLevel: SmartBatteryAlertLevel.normal,
      ),
      zoneContaining: zone,
      signedDistanceToZone: -50,
      nearestZone: zone,
      signedDistanceToNearest: -50,
      now: DateTime(2026, 1, 1, 12),
    );

    final kinds = eval.newAlerts.map((a) => a.kind).toList();
    expect(kinds, contains(FlightAlertKind.geofenceEntry));
    // Vento forte só soa depois de alguns ciclos seguidos (evita pico isolado
    // do IMU virar aviso falso de vento). Um ciclo só não deve avisar.
    expect(kinds, isNot(contains(FlightAlertKind.windStrong)));
    var windAlertCount = 0;
    for (int i = 1; i <= 6; i++) {
      final follow = monitor.evaluate(
        telemetry: telemetryInZone,
        settings: settings,
        battery: const SmartBatteryRthSnapshot(
          currentBatteryPercent: 74,
          currentVoltage: 7.9,
          requiredRthBatteryPercent: 18,
          estimatedReturnSeconds: 90,
          alertLevel: SmartBatteryAlertLevel.normal,
        ),
        zoneContaining: zone,
        signedDistanceToZone: -50,
        nearestZone: zone,
        signedDistanceToNearest: -50,
        now: DateTime(2026, 1, 1, 12, 0, i),
      );
      windAlertCount += follow.newAlerts
          .where((a) => a.kind == FlightAlertKind.windStrong)
          .length;
    }
    expect(windAlertCount, greaterThan(0));
    expect(eval.insideRestrictedZone, isTrue);
    expect(eval.activeZone?.name, 'Zona Restrita Teste');
    // Nenhuma ação automática: o monitor não muda estado de voo sozinho.
    expect(monitor.rthPromptActive, isFalse);

    // Bateria só dá para o retorno -> pede confirmação (não aciona nada).
    final evalRth = monitor.evaluate(
      telemetry: telemetryInZone.copyWith(batteryPercent: 17, batteryVoltage: 6.95),
      settings: settings,
      battery: const SmartBatteryRthSnapshot(
        currentBatteryPercent: 17,
        currentVoltage: 6.95,
        requiredRthBatteryPercent: 18,
        estimatedReturnSeconds: 100,
        alertLevel: SmartBatteryAlertLevel.criticalAutoRth,
      ),
      zoneContaining: null,
      signedDistanceToZone: 900,
      nearestZone: zone,
      signedDistanceToNearest: 900,
      now: DateTime(2026, 1, 1, 12, 1),
    );
    final rthAlert = evalRth.newAlerts
        .where((a) => a.kind == FlightAlertKind.rthCritical)
        .toList();
    expect(rthAlert, isNotEmpty);
    expect(rthAlert.first.requiresConfirmation, isTrue);
    expect(rthAlert.first.actionLabel, 'Acionar RTH');
    expect(monitor.rthPromptActive, isTrue);
    monitor.dismissRthPrompt();
    expect(monitor.rthPromptActive, isFalse);
  });

  testWidgets('Álbum mostra filtros Tudo/Fotos/Vídeos/Favoritos e botão Salvar em Fotos',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    late Directory tmpDir;
    late DroneController ctrl;
    await tester.runAsync(() async {
      tmpDir = await Directory.systemTemp.createTemp('skyfly_album_');
      OfflineMapCacheManager.instance.setOverrideRootDirForTest(tmpDir);
      GeoZoneService.instance.setOverrideRootDirForTest(tmpDir);
      FlightAlertManager.instance.setOverrideRootDirForTest(tmpDir);
      ctrl = DroneController(overrideStorageDirForTest: tmpDir);
      await ctrl.refreshMediaAlbum();
    });
    addTearDown(() async {
      OfflineMapCacheManager.instance.setOverrideRootDirForTest(null);
      GeoZoneService.instance.setOverrideRootDirForTest(null);
      FlightAlertManager.instance.setOverrideRootDirForTest(null);
      await tester.runAsync(() async {
        if (await tmpDir.exists()) await tmpDir.delete(recursive: true);
      });
    });

    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: ctrl,
        child: MaterialApp(key: UniqueKey(), home: const AlbumScreen()),
      ),
    );
    await tester.pump(const Duration(milliseconds: 60));

    expect(find.byType(AlbumScreen), findsOneWidget);
    // Filtros do Álbum (SegmentedButton Material).
    expect(find.text('Tudo'), findsWidgets);
    expect(find.text('Fotos'), findsWidgets);
    expect(find.text('Vídeos'), findsWidgets);
    expect(find.text('Favoritos'), findsWidgets);
    expect(find.textContaining('toque em'), findsOneWidget);

    // Abre o visualizador da primeira mídia e verifica o botão de download.
    final grid = find.byType(GridView);
    if (grid.evaluate().isNotEmpty && ctrl.mediaItems.isNotEmpty) {
      await tester.tap(find.text(ctrl.mediaItems.first.title));
      await tester.pump(const Duration(milliseconds: 60));
      expect(find.text('Salvar em Fotos'), findsOneWidget);
      await tester.tap(find.text('Salvar em Fotos'));
      await tester.pump(const Duration(milliseconds: 30));
    }

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    ctrl.dispose();
  });

  test('FollowActivityLog descreve cada ação (ré, seguindo, girando, freando) e registra no log', () {
    VisualTrackGuidance guide({
      bool visible = true,
      bool braking = false,
      bool backing = false,
      double yaw = 0.0,
      double pitch = 0.0,
      double dist = 4.0,
      double approach = 0.0,
    }) =>
        VisualTrackGuidance(
          command: ControlInput(pitch: pitch, yaw: yaw),
          isBraking: braking,
          isBackingUp: backing,
          targetVisible: visible,
          estimatedDistanceMeters: dist,
          approachSpeedMs: approach,
        );

    var now = DateTime(2026, 11, 29, 16, 0, 0);
    final log = FollowActivityLog();

    // 1. Sem alvo
    log.record(
      guidance: guide(visible: false),
      targetDistanceMeters: 4.0,
      now: now,
    );
    expect(log.current!.kind, FollowActionKind.seekingTarget);
    expect(log.headline, contains('Não estou vendo o alvo'));

    // 2. Seguindo (avançando)
    now = now.add(const Duration(seconds: 1));
    expect(
      log.record(
        guidance: guide(pitch: 0.30, dist: 6.2),
        targetDistanceMeters: 4.0,
        now: now,
      ),
      isTrue,
    );
    expect(log.current!.kind, FollowActionKind.following);
    expect(log.headline, contains('Seguindo a pessoa'));

    // 3. Dando ré (pessoa veio na direção do drone) — evento de segurança
    now = now.add(const Duration(milliseconds: 400));
    log.record(
      guidance: guide(pitch: -0.35, backing: true, dist: 2.8, approach: 1.4),
      targetDistanceMeters: 4.0,
      now: now,
    );
    expect(log.current!.kind, FollowActionKind.backingUp);
    expect(log.current!.kind.isBacking, isTrue);
    expect(log.headline, contains('DANDO RÉ'));
    expect(log.headline, contains('2.8 m'));

    // 4. Girando para a direita (mantendo distância)
    now = now.add(const Duration(milliseconds: 400));
    log.record(
      guidance: guide(yaw: 0.35, dist: 4.05),
      targetDistanceMeters: 4.0,
      now: now,
    );
    expect(log.current!.kind, FollowActionKind.turningRight);
    expect(log.headline, contains('DIREITA'));

    // 5. Mantendo (sem pitch/yaw)
    now = now.add(const Duration(milliseconds: 400));
    log.record(
      guidance: guide(dist: 4.0),
      targetDistanceMeters: 4.0,
      now: now,
    );
    expect(log.current!.kind, FollowActionKind.holding);

    // 6. Freando (alvo muito perto)
    now = now.add(const Duration(milliseconds: 400));
    log.record(
      guidance: guide(braking: true, pitch: -0.5, dist: 1.1),
      targetDistanceMeters: 4.0,
      now: now,
    );
    expect(log.current!.kind, FollowActionKind.braking);
    expect(log.headline, contains('FREANDO'));

    // 7. Piloto assumiu os sticks
    now = now.add(const Duration(milliseconds: 400));
    log.record(
      guidance: guide(pitch: -0.5, dist: 1.1),
      targetDistanceMeters: 4.0,
      now: now,
      pilotOverride: true,
    );
    expect(log.current!.kind, FollowActionKind.pilotOverride);

    // O log guardou cada mudança de ação, em ordem, com horário.
    final kinds = log.entries.map((e) => e.kind).toList();
    expect(kinds, contains(FollowActionKind.following));
    expect(kinds, contains(FollowActionKind.backingUp));
    expect(kinds, contains(FollowActionKind.turningRight));
    expect(kinds, contains(FollowActionKind.holding));
    expect(kinds, contains(FollowActionKind.braking));
    expect(log.segmentCount, greaterThanOrEqualTo(5));
    expect(log.entries.first.timeLabel, matches(RegExp(r'^\d{2}:\d{2}:\d{2}$')));
    expect(log.toPlainText(), contains('RÉ'));
    expect(log.entries.length, lessThanOrEqualTo(FollowActivityLog.maxEntries));
  });

  test('FollowActivityLog não polui o log: repete só a cada 3 s e registra ré/freio sempre', () {
    var now = DateTime(2026, 11, 29, 17, 0, 0);
    final log = FollowActivityLog();
    VisualTrackGuidance holding(double d) => VisualTrackGuidance(
          command: const ControlInput(),
          targetVisible: true,
          estimatedDistanceMeters: d,
        );

    log.record(guidance: holding(4.0), targetDistanceMeters: 4.0, now: now);
    final afterFirst = log.entries.length;

    // 10 ciclos de 200 ms (< 3 s) mantendo a mesma ação e distância.
    for (int i = 0; i < 10; i++) {
      now = now.add(const Duration(milliseconds: 200));
      log.record(guidance: holding(4.0), targetDistanceMeters: 4.0, now: now);
    }
    expect(log.entries.length, afterFirst);

    // Caso o piloto faça o drone fechar para 3.0 m (ação continua "MANTENDO",
    // mas a distância mudou), o heartbeat de 3 s registra a nova distância.
    now = now.add(const Duration(seconds: 2));
    log.record(guidance: holding(3.0), targetDistanceMeters: 4.0, now: now);
    expect(log.entries.length, afterFirst + 1);
    expect(log.entries.last.distanceMeters, 3.0);

    // Ré entra SEMPRE, mesmo dentro da janela de 3 s.
    now = now.add(const Duration(milliseconds: 200));
    log.record(
      guidance: VisualTrackGuidance(
        command: const ControlInput(pitch: -0.3),
        targetVisible: true,
        isBackingUp: true,
        estimatedDistanceMeters: 2.6,
        approachSpeedMs: 1.2,
      ),
      targetDistanceMeters: 4.0,
      now: now,
    );
    expect(log.entries.last.kind, FollowActionKind.backingUp);
  });

  // ============ v1.0.28: mapa sem "Map data not yet available" ============

  test('OfflineTileSniffer rejeita o cartão "Map data not yet available"', () {
    // Cartão cinza claro com um "texto" branco no meio (caso ESRI).
    final card = img.Image(width: 128, height: 128);
    img.fill(card, color: img.ColorRgb8(204, 204, 204));
    for (int y = 58; y < 66; y++) {
      for (int x = 30; x < 100; x++) {
        if ((x ~/ 4 + y ~/ 3) % 5 != 0) {
          card.setPixelRgb(x, y, 245, 245, 245);
        }
      }
    }
    final cardJpg = Uint8List.fromList(img.encodeJpg(card, quality: 70));
    expect(OfflineTileSniffer.isPlaceholderCard(cardJpg), isTrue);

    // Imagem real de terreno (muito verde/marrom e com relevo) NÃO é cartão.
    final terrain = img.Image(width: 128, height: 128);
    final rnd = math.Random(7);
    for (int y = 0; y < 128; y++) {
      for (int x = 0; x < 128; x++) {
        final v = rnd.nextInt(60);
        terrain.setPixelRgb(x, y, 60 + v, 90 + v, 40 + v);
      }
    }
    final terrainJpg = Uint8List.fromList(img.encodeJpg(terrain, quality: 80));
    expect(OfflineTileSniffer.isPlaceholderCard(terrainJpg), isFalse);
  });

  test('Mapa: tile exato salvo como cartão cinza é marcado e o pai real é usado',
      () async {
    final tmp = await Directory.systemTemp.createTemp('skyfly_tiles28_');
    addTearDown(() async {
      try {
        await tmp.delete(recursive: true);
      } catch (_) {}
    });
    OfflineMapCacheManager.instance.setOverrideRootDirForTest(tmp);

    // Tile "ruim" salvo em z14 (cartão cinza) e tile "bom" salvo em z13 (pai).
    final badCard = img.Image(width: 128, height: 128);
    img.fill(badCard, color: img.ColorRgb8(204, 204, 204));
    for (int y = 60; y < 64; y++) {
      for (int x = 25; x < 105; x++) {
        badCard.setPixelRgb(x, y, 250, 250, 250);
      }
    }
    final badBytes = Uint8List.fromList(img.encodeJpg(badCard, quality: 70));

    final good = img.Image(width: 128, height: 128);
    final rnd = math.Random(3);
    for (int y = 0; y < 128; y++) {
      for (int x = 0; x < 128; x++) {
        final v = rnd.nextInt(70);
        good.setPixelRgb(x, y, 90 + v, 120 + v, 70 + v);
      }
    }
    final goodBytes = Uint8List.fromList(img.encodeJpg(good, quality: 85));

    final layer = OfflineMapCacheManager.satelliteLayerKey;
    final badFile = File('${tmp.path}/$layer/14/100/200.tile');
    await badFile.create(recursive: true);
    await badFile.writeAsBytes(badBytes);
    final goodFile = File('${tmp.path}/$layer/13/50/100.tile');
    await goodFile.create(recursive: true);
    await goodFile.writeAsBytes(goodBytes);

    // Exato: é cartão → vem marcado como placeholder.
    final exactHit =
        await OfflineMapCacheManager.instance.lookupCachedTileOrParent(
      layer,
      14,
      100,
      200,
      allowParent: false,
      allowCrossLayer: false,
    );
    expect(exactHit, isNotNull);
    expect(exactHit!.placeholder, isTrue);

    // Sem o exato, o pai real é devolvido (nada de cartão cinza na tela).
    final parentHit =
        await OfflineMapCacheManager.instance.lookupCachedTileOrParent(
      layer,
      14,
      100,
      200,
      allowExact: false,
      allowParent: true,
      allowCrossLayer: false,
    );
    expect(parentHit, isNotNull);
    expect(parentHit!.placeholder, isFalse);
    expect(parentHit.dz, 1);

    OfflineMapCacheManager.instance.setOverrideRootDirForTest(null);
  });

  // ============ v1.0.28: vento só com o drone no ar ============

  test('Vento forte só com o drone no ar: armado no chão com inclinação não conta',
      () {
    const noChao = DroneTelemetry(
      isMotorsArmed: true,
      altitudeMeters: 0.0,
      downwardSensorMeters: 0.0,
      rollDeg: 6.0,
      pitchDeg: -7.0,
      horizontalSpeedMs: 0.0,
    );
    expect(FlightSample.estimateWindSpeedMs(noChao), 0.0);

    const noAr = DroneTelemetry(
      isMotorsArmed: true,
      altitudeMeters: 12.0,
      rollDeg: 6.0,
      pitchDeg: 7.0,
      horizontalSpeedMs: 0.0,
    );
    expect(FlightSample.estimateWindSpeedMs(noAr), greaterThan(2.0));
  });

  test('FlightSafetyMonitor não grita "vento forte" com pico isolado', () {
    final monitor = FlightSafetyMonitor();
    const settings = FlightSettings();
    // Um único ciclo com inclinação alta (pico) e depois normal.
    final spike = monitor.evaluate(
      telemetry: const DroneTelemetry(
        isMotorsArmed: true,
        altitudeMeters: 15.0,
        rollDeg: 12.0,
        pitchDeg: 12.0,
        batteryPercent: 80.0,
        batteryVoltage: 7.9,
        satellites: 12,
        gpsModeEnabled: true,
      ),
      settings: settings,
      battery: const SmartBatteryRthSnapshot(),
    );
    expect(
      spike.newAlerts.any((a) => a.kind == FlightAlertKind.windStrong),
      isFalse,
    );

    // Vento sustentado por vários ciclos: agora sim avisa.
    var sawWindAlert = false;
    for (int i = 0; i < 6; i++) {
      final ev = monitor.evaluate(
        telemetry: const DroneTelemetry(
          isMotorsArmed: true,
          altitudeMeters: 15.0,
          rollDeg: 16.0,
          pitchDeg: 16.0,
          horizontalSpeedMs: 0.0,
          batteryPercent: 80.0,
          batteryVoltage: 7.9,
          satellites: 12,
          gpsModeEnabled: true,
        ),
        settings: settings,
        battery: const SmartBatteryRthSnapshot(),
      );
      if (ev.newAlerts.any((a) => a.kind == FlightAlertKind.windStrong)) {
        sawWindAlert = true;
      }
    }
    expect(sawWindAlert, isTrue);
  });

  // ============ v1.0.28: trim só com o dedo no stick ============

  test('Trim não inclina o drone quando o piloto soltou os sticks', () async {
    SharedPreferences.setMockInitialValues({});
    late Directory tmpDir;
    late DroneController ctrl;
    tmpDir = await Directory.systemTemp.createTemp('skyfly_trim_');
    ctrl = DroneController(overrideStorageDirForTest: tmpDir);
    addTearDown(() async {
      ctrl.dispose();
      try {
        await tmpDir.delete(recursive: true);
      } catch (_) {}
    });

    ctrl.updateSettings(
      ctrl.settings.copyWith(pitchTrim: 0.12, applyTrimAlways: false),
    );
    // Nunca encostou no stick.
    expect(ctrl.pilotoNosSticks, isFalse);

    // Com o dedo no stick, o trim volta a valer (ajuste fino de verdade).
    ctrl.updateStickInput(const ControlInput(pitch: 0.0, roll: 0.0));
    expect(ctrl.pilotoNosSticks, isFalse);
    ctrl.updateStickInput(const ControlInput(pitch: -0.30));
    expect(ctrl.pilotoNosSticks, isTrue);

    // releaseManualControl derruba o "dedo" e zera o comando.
    ctrl.releaseManualControl(force: true);
    expect(ctrl.pilotoNosSticks, isFalse);
  });

  // ============ v1.0.28: vídeo do voo (mapa + caminho) ============

  test('Vídeo do voo desenha o caminho e gera GIF com o drone em movimento',
      () async {
    final samples = <FlightSample>[];
    for (int i = 0; i <= 40; i++) {
      samples.add(FlightSample(
        elapsedMs: i * 1000,
        latitude: -22.5760 + i * 0.00006,
        longitude: -44.9600 + i * 0.00009,
        altitudeMeters: 20.0 + i * 0.2,
        distanceToHomeMeters: i * 2.0,
        horizontalSpeedMs: 4.0,
        verticalSpeedMs: 0.3,
        rollDeg: 1.0,
        pitchDeg: 2.0,
        yawDeg: 45.0,
        batteryPercent: 90.0 - i * 0.2,
        batteryVoltage: 7.9,
        satellites: 12,
        gpsLocationOk: true,
        gpsModeEnabled: true,
        flightModeLabel: 'GPS',
        isMotorsArmed: true,
        isRthActive: false,
        wifiSignalPercent: 80,
        windSpeedMs: 2.0,
      ));
    }
    final summary = FlightRecordSummary(
      id: 'video_test',
      title: 'Voo de teste',
      startedAt: DateTime(2026, 11, 29, 9, 0),
      endedAt: DateTime(2026, 11, 29, 9, 1),
      durationSeconds: 40,
      modeName: 'Simulador L900',
      maxAltitudeMeters: 28.0,
      maxDistanceMeters: 80.0,
      maxSpeedMs: 4.0,
      minBatteryPercent: 82.0,
      sampleCount: samples.length,
      homeLatitude: -22.5760,
      homeLongitude: -44.9600,
      lastLatitude: samples.last.latitude,
      lastLongitude: samples.last.longitude,
      maxSatellites: 12,
      minSatellites: 10,
      flightEnvironmentMode: 'GPS',
    );
    final record = FlightRecord(summary: summary, samples: samples);

    final result = await FlightReplayVideoExporter.render(
      record,
      frames: 6,
      width: 180,
      height: 320,
    );
    expect(result.ok, isTrue);
    expect(result.bytes, isNotNull);
    expect(result.frameCount, 6);
    // Cabeçalho GIF89a e assinatura de animação NETSCAPE2.0.
    final bytes = result.bytes!;
    expect(String.fromCharCodes(bytes.sublist(0, 6)), 'GIF89a');
    final asString = String.fromCharCodes(
      bytes.sublist(0, math.min(bytes.length, 800)),
    );
    expect(asString.contains('NETSCAPE2.0'), isTrue);
    expect(bytes.length, greaterThan(2000));
  });
}
