import 'dart:io';
import 'package:flutter/services.dart';

class WifiLinkInfo {
  final String ssid;
  final String localIp;
  final String gatewayIp;
  final int rssi;
  final bool boundToWifi;

  const WifiLinkInfo({
    this.ssid = '',
    this.localIp = '',
    this.gatewayIp = '',
    this.rssi = -60,
    this.boundToWifi = false,
  });

  bool get hasGateway => gatewayIp.isNotEmpty && gatewayIp != '0.0.0.0';
}

/// Bridge nativo com Android/iOS para:
/// 1) Forçar tráfego UDP/TCP do app para a interface Wi-Fi do drone (mesmo sem internet).
/// 2) Ler SSID, RSSI, IP local e IP real do gateway DHCP (via LinkProperties/dhcpInfo no Android e fallback por sub-rede no iOS).
class WifiNetworkBridge {
  static const _channel = MethodChannel('com.skyfly.l900/wifi');

  static Future<bool> bindProcessToDroneWifi() async {
    if (!Platform.isAndroid) return false;
    try {
      final res = await _channel.invokeMethod<bool>('bindProcessToWifi');
      return res ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<void> unbindWifi() async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod<void>('unbindWifi');
    } catch (_) {}
  }

  static Future<WifiLinkInfo> getWifiInfo({bool bindFirst = true}) async {
    bool bound = false;
    if (bindFirst) {
      bound = await bindProcessToDroneWifi();
    }

    if (Platform.isAndroid) {
      try {
        final map = await _channel.invokeMapMethod<String, dynamic>('getWifiInfo');
        if (map != null) {
          final ssid = (map['ssid'] as String?) ?? '';
          final localIp = (map['localIp'] as String?) ?? '';
          final gatewayIp = (map['gatewayIp'] as String?) ?? '';
          final rssi = (map['rssi'] as int?) ?? -60;
          final nativeBound = (map['boundToWifi'] as bool?) ?? bound;
          if (localIp.isNotEmpty || gatewayIp.isNotEmpty) {
            final inferredGateway =
                (gatewayIp.isNotEmpty && gatewayIp != '0.0.0.0')
                    ? gatewayIp
                    : _inferGatewayFromLocalIp(localIp);
            return WifiLinkInfo(
              ssid: ssid,
              localIp: localIp,
              gatewayIp: inferredGateway,
              rssi: rssi,
              boundToWifi: nativeBound,
            );
          }
        }
      } catch (_) {}
    }

    // Fallback via NetworkInterface (iOS ou Android sem permissão de localização)
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );

      String bestLocal = '';
      String bestGw = '';
      int bestScore = -1;

      for (final iface in interfaces) {
        final name = iface.name.toLowerCase();
        // Ignora interfaces celulares/VPN/túneis
        if (name.contains('pdp') ||
            name.contains('rmnet') ||
            name.contains('ccmni') ||
            name.contains('tun') ||
            name.contains('utun') ||
            name.contains('ppp')) {
          continue;
        }
        for (final addr in iface.addresses) {
          final ip = addr.address;
          final parts = ip.split('.');
          if (parts.length != 4) continue;
          final score = _scoreDroneSubnet(ip, name);
          if (score > bestScore) {
            bestScore = score;
            bestLocal = ip;
            bestGw = _inferGatewayFromLocalIp(ip);
          }
        }
      }

      if (bestLocal.isNotEmpty) {
        return WifiLinkInfo(
          localIp: bestLocal,
          gatewayIp: bestGw,
          boundToWifi: bound,
        );
      }
    } catch (_) {}

    return WifiLinkInfo(boundToWifi: bound);
  }

  static int _scoreDroneSubnet(String ip, String ifaceName) {
    int score = 0;
    if (ifaceName.contains('en') || ifaceName.contains('wlan')) score += 10;
    if (ip.startsWith('192.168.80.')) return score + 100; // JieLi / HF / RxDrone
    if (ip.startsWith('192.168.169.')) return score + 95; // FLOW-UFO / BL60x
    if (ip.startsWith('192.168.1.')) return score + 90; // KY-UFO / CooingDV / L900
    if (ip.startsWith('192.168.8.')) return score + 85; // L900 Pro lote alternativo
    if (ip.startsWith('192.168.0.')) return score + 80; // Lewei / L900
    if (ip.startsWith('172.16.10.')) return score + 82; // L900 / HFun chipset alternativo
    if (ip.startsWith('192.168.4.')) return score + 75;
    if (ip.startsWith('192.168.')) return score + 50;
    if (ip.startsWith('172.16.')) return score + 40;
    return score + 10;
  }

  static String _inferGatewayFromLocalIp(String localIp) {
    final parts = localIp.split('.');
    if (parts.length == 4) {
      return '${parts[0]}.${parts[1]}.${parts[2]}.1';
    }
    return '';
  }
}
