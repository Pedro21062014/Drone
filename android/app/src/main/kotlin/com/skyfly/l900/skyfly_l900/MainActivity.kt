package com.skyfly.l900.skyfly_l900

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.wifi.WifiManager
import android.os.Build
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.net.InetAddress
import java.nio.ByteBuffer
import java.nio.ByteOrder

class MainActivity : FlutterActivity() {
    private val CHANNEL = "com.skyfly.l900/wifi"

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "bindToWifi" -> {
                        val bound = bindProcessToWifi()
                        result.success(bound)
                    }
                    "unbindWifi" -> {
                        unbindProcessFromWifi()
                        result.success(true)
                    }
                    "getWifiInfo" -> {
                        result.success(getWifiNetworkInfo())
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun bindProcessToWifi(): Boolean {
        return try {
            val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
            val wifiNetwork = findWifiNetwork(cm)
            if (wifiNetwork != null) {
                cm.bindProcessToNetwork(wifiNetwork)
                true
            } else {
                false
            }
        } catch (_: Exception) {
            false
        }
    }

    private fun unbindProcessFromWifi() {
        try {
            val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
            cm.bindProcessToNetwork(null)
        } catch (_: Exception) {
        }
    }

    @Suppress("DEPRECATION")
    private fun findWifiNetwork(cm: ConnectivityManager): Network? {
        for (network in cm.allNetworks) {
            val caps = cm.getNetworkCapabilities(network)
            if (caps != null && caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)) {
                return network
            }
        }
        return null
    }

    @Suppress("DEPRECATION")
    private fun getWifiNetworkInfo(): Map<String, Any?> {
        val infoMap = mutableMapOf<String, Any?>()
        try {
            val wm = applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
            val wifiInfo = wm.connectionInfo
            val dhcp = wm.dhcpInfo

            val rawSsid = wifiInfo?.ssid ?: ""
            val cleanSsid = rawSsid.replace("\"", "")
            infoMap["ssid"] = if (cleanSsid == "<unknown ssid>") "" else cleanSsid
            infoMap["rssi"] = wifiInfo?.rssi ?: -90
            infoMap["gatewayIp"] = intToIp(dhcp?.gateway ?: 0)
            infoMap["localIp"] = intToIp(dhcp?.ipAddress ?: 0)

            // Fallback se dhcp.gateway vier 0 mas tivermos localIp (ex: 192.168.1.100 -> 192.168.1.1)
            val gw = infoMap["gatewayIp"] as? String ?: ""
            val local = infoMap["localIp"] as? String ?: ""
            if ((gw.isEmpty() || gw == "0.0.0.0") && local.contains(".")) {
                val parts = local.split(".")
                if (parts.size == 4) {
                    infoMap["gatewayIp"] = "${parts[0]}.${parts[1]}.${parts[2]}.1"
                }
            }
        } catch (_: Exception) {
        }
        return infoMap
    }

    private fun intToIp(ipInt: Int): String {
        if (ipInt == 0) return ""
        val bytes = ByteBuffer.allocate(4).order(ByteOrder.LITTLE_ENDIAN).putInt(ipInt).array()
        return try {
            InetAddress.getByAddress(bytes).hostAddress ?: ""
        } catch (_: Exception) {
            ""
        }
    }
}
