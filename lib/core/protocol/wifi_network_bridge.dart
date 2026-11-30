import 'dart:io';
import 'package:flutter/services.dart';

class WifiLinkInfo {
  final String ssid;
  final String gatewayIp;
  final String localIp;
  final int rssi;
  final bool boundToWifi;

  const WifiLinkInfo({
    this.ssid = '',
    this.gatewayIp = '',
    this.localIp = '',
    this.rssi = -90,
    this.boundToWifi = false,
  });
}

/// Ponte nativa para forçar tráfego UDP/TCP pela rede Wi-Fi do drone no Android
/// (mesmo quando o 4G/5G está ligado e o Wi-Fi do drone não tem internet) e
/// detectar automaticamente o IP de Gateway do L900.
class WifiNetworkBridge {
  static const _channel = MethodChannel('com.skyfly.l900/wifi');

  static Future<bool> bindToWifi() async {
    if (!Platform.isAndroid) return true;
    try {
      final ok = await _channel.invokeMethod<bool>('bindToWifi');
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<void> unbindWifi() async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod('unbindWifi');
    } catch (_) {}
  }

  static Future<WifiLinkInfo> getWifiInfo({bool bindFirst = true}) async {
    bool bound = false;
    if (Platform.isAndroid) {
      if (bindFirst) {
        bound = await bindToWifi();
      }
      try {
        final map = await _channel.invokeMapMethod<String, dynamic>('getWifiInfo');
        if (map != null) {
          final gw = (map['gatewayIp'] as String?) ?? '';
          final local = (map['localIp'] as String?) ?? '';
          if (gw.isNotEmpty) {
            return WifiLinkInfo(
              ssid: (map['ssid'] as String?) ?? '',
              gatewayIp: gw,
              localIp: local,
              rssi: (map['rssi'] as int?) ?? -60,
              boundToWifi: bound,
            );
          }
        }
      } catch (_) {}
    }

    // Fallback multiplataforma (iOS + Android): inspeciona interfaces locais
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      for (final iface in interfaces) {
        final name = iface.name.toLowerCase();
        if (name.contains('wlan') || name.contains('en0') || name.contains('wifi')) {
          for (final addr in iface.addresses) {
            final ip = addr.address;
            final parts = ip.split('.');
            if (parts.length == 4) {
              return WifiLinkInfo(
                ssid: name,
                localIp: ip,
                gatewayIp: '${parts[0]}.${parts[1]}.${parts[2]}.1',
                rssi: -55,
                boundToWifi: bound,
              );
            }
          }
        }
      }
    } catch (_) {}

    return WifiLinkInfo(boundToWifi: bound);
  }
}
