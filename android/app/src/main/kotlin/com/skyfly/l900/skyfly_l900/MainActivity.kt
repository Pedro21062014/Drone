package com.skyfly.l900.skyfly_l900

import android.content.Context
import android.graphics.ImageFormat
import android.graphics.Rect
import android.graphics.YuvImage
import android.media.Image
import android.media.MediaCodec
import android.media.MediaFormat
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.net.Inet4Address
import java.nio.ByteBuffer
import java.util.Collections
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    private val wifiChannelName = "com.skyfly.l900/wifi"
    private val videoChannelName = "com.skyfly.l900/video_decoder"

    private var boundNetwork: Network? = null
    private val trackedWifiNetworks: MutableSet<Network> =
        Collections.synchronizedSet(mutableSetOf())
    private var wifiCallback: ConnectivityManager.NetworkCallback? = null

    private val mainHandler = Handler(Looper.getMainLooper())
    private val videoExecutor = Executors.newSingleThreadExecutor()
    private val annexBDecoder = AndroidAnnexBDecoder()

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        registerWifiTracker()
    }

    override fun onDestroy() {
        unregisterWifiTracker()
        videoExecutor.execute { annexBDecoder.reset() }
        videoExecutor.shutdown()
        super.onDestroy()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, wifiChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "bindProcessToWifi" -> result.success(bindProcessToWifi())
                    "unbindWifi" -> {
                        unbindWifi()
                        result.success(true)
                    }
                    "getWifiInfo" -> result.success(readWifiInfo())
                    else -> result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, videoChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "decodeAnnexB" -> {
                        val bytes = call.argument<ByteArray>("data")
                        val isHevc = call.argument<Boolean>("isHevc") ?: false
                        if (bytes == null || bytes.isEmpty()) {
                            result.success(null)
                            return@setMethodCallHandler
                        }
                        videoExecutor.execute {
                            val jpeg = try {
                                annexBDecoder.decodeFrame(bytes, isHevc)
                            } catch (_: Throwable) {
                                null
                            }
                            mainHandler.post { result.success(jpeg) }
                        }
                    }
                    "reset" -> {
                        videoExecutor.execute {
                            annexBDecoder.reset()
                            mainHandler.post { result.success(true) }
                        }
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun registerWifiTracker() {
        try {
            val cm = applicationContext.getSystemService(Context.CONNECTIVITY_SERVICE)
                as? ConnectivityManager ?: return
            val request = NetworkRequest.Builder()
                .addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
                .build()
            val cb = object : ConnectivityManager.NetworkCallback() {
                override fun onAvailable(network: Network) {
                    trackedWifiNetworks.add(network)
                }

                override fun onLost(network: Network) {
                    trackedWifiNetworks.remove(network)
                    if (boundNetwork == network) {
                        boundNetwork = null
                    }
                }
            }
            wifiCallback = cb
            cm.registerNetworkCallback(request, cb)
        } catch (_: Throwable) {
        }
    }

    private fun unregisterWifiTracker() {
        try {
            val cm = applicationContext.getSystemService(Context.CONNECTIVITY_SERVICE)
                as? ConnectivityManager ?: return
            wifiCallback?.let { cm.unregisterNetworkCallback(it) }
            wifiCallback = null
        } catch (_: Throwable) {
        }
    }

    @Suppress("DEPRECATION")
    private fun findBestDroneWifiNetwork(cm: ConnectivityManager): Network? {
        val candidates = mutableListOf<Network>()
        synchronized(trackedWifiNetworks) {
            candidates.addAll(trackedWifiNetworks)
        }
        try {
            cm.allNetworks.forEach { n ->
                if (!candidates.contains(n)) candidates.add(n)
            }
        } catch (_: Throwable) {
        }
        cm.activeNetwork?.let { if (!candidates.contains(it)) candidates.add(it) }

        var fallbackWifi: Network? = null
        for (net in candidates) {
            val caps = cm.getNetworkCapabilities(net) ?: continue
            if (!caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)) continue
            // Prioriza o Wi-Fi sem internet (AP do drone) se houver mais de um Wi-Fi
            if (!caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) ||
                !caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)
            ) {
                return net
            }
            if (fallbackWifi == null) fallbackWifi = net
        }
        return fallbackWifi
    }

    private fun bindProcessToWifi(): Boolean {
        val cm = applicationContext.getSystemService(Context.CONNECTIVITY_SERVICE)
            as? ConnectivityManager ?: return false

        val target = findBestDroneWifiNetwork(cm) ?: return false
        val ok = cm.bindProcessToNetwork(target)
        if (ok) {
            boundNetwork = target
        }
        return ok
    }

    private fun unbindWifi() {
        val cm = applicationContext.getSystemService(Context.CONNECTIVITY_SERVICE)
            as? ConnectivityManager ?: return
        cm.bindProcessToNetwork(null)
        boundNetwork = null
    }

    @Suppress("DEPRECATION")
    private fun readWifiInfo(): Map<String, Any> {
        val cm = applicationContext.getSystemService(Context.CONNECTIVITY_SERVICE)
            as? ConnectivityManager
        val wm = applicationContext.getSystemService(Context.WIFI_SERVICE)
            as? WifiManager

        var localIp = ""
        var gatewayIp = ""

        // 1) Fonte moderna (Android 10-16): LinkProperties da rede Wi-Fi do drone
        if (cm != null) {
            val wifiNet = boundNetwork ?: findBestDroneWifiNetwork(cm)
            if (wifiNet != null) {
                val linkProps = cm.getLinkProperties(wifiNet)
                if (linkProps != null) {
                    for (la in linkProps.linkAddresses) {
                        val addr = la.address
                        if (addr is Inet4Address && !addr.isLoopbackAddress) {
                            localIp = addr.hostAddress ?: ""
                            break
                        }
                    }
                    for (route in linkProps.routes) {
                        val gw = route.gateway
                        if (gw is Inet4Address) {
                            val host = gw.hostAddress ?: ""
                            if (host.isNotEmpty() && host != "0.0.0.0") {
                                gatewayIp = host
                                if (route.isDefaultRoute) break
                            }
                        }
                    }
                }
            }
        }

        // 2) Fallback WifiManager.connectionInfo / dhcpInfo
        val info = wm?.connectionInfo
        val dhcp = wm?.dhcpInfo
        val rawSsid = info?.ssid ?: ""
        val cleanSsid = rawSsid.replace("\"", "").let {
            if (it == "<unknown ssid>") "" else it
        }
        val rssi = info?.rssi ?: -60

        if (localIp.isEmpty() && dhcp != null && dhcp.ipAddress != 0) {
            localIp = intToIp(dhcp.ipAddress)
        }
        if (gatewayIp.isEmpty() && dhcp != null && dhcp.gateway != 0) {
            gatewayIp = intToIp(dhcp.gateway)
        }
        if (gatewayIp.isEmpty() && localIp.isNotEmpty()) {
            val parts = localIp.split(".")
            if (parts.size == 4) {
                gatewayIp = "${parts[0]}.${parts[1]}.${parts[2]}.1"
            }
        }

        return mapOf(
            "ssid" to cleanSsid,
            "rssi" to rssi,
            "localIp" to localIp,
            "gatewayIp" to gatewayIp,
            "boundToWifi" to (boundNetwork != null)
        )
    }

    private fun intToIp(ip: Int): String {
        return "${ip and 0xFF}.${(ip shr 8) and 0xFF}.${(ip shr 16) and 0xFF}.${(ip shr 24) and 0xFF}"
    }
}

private class AndroidAnnexBDecoder {
    private var codec: MediaCodec? = null
    private var configuredHevc: Boolean = false
    private var lastSps: ByteArray? = null
    private var lastPps: ByteArray? = null
    private var lastVps: ByteArray? = null
    private var ptsUs: Long = 0L

    fun reset() {
        try {
            codec?.stop()
        } catch (_: Throwable) {
        }
        try {
            codec?.release()
        } catch (_: Throwable) {
        }
        codec = null
        lastSps = null
        lastPps = null
        lastVps = null
        ptsUs = 0L
    }

    fun decodeFrame(annexBData: ByteArray, isHevc: Boolean): ByteArray? {
        if (codec != null && configuredHevc != isHevc) {
            reset()
        }

        val nalUnits = splitAnnexBNalUnits(annexBData)
        if (nalUnits.isEmpty()) return null

        var hasConfigUpdate = false
        var hasSlice = false

        for (nal in nalUnits) {
            if (nal.isEmpty()) continue
            if (!isHevc) {
                val nalType = nal[0].toInt() and 0x1F
                when (nalType) {
                    7 -> {
                        if (lastSps == null || !lastSps!!.contentEquals(nal)) {
                            lastSps = nal
                            hasConfigUpdate = true
                        }
                    }
                    8 -> {
                        if (lastPps == null || !lastPps!!.contentEquals(nal)) {
                            lastPps = nal
                            hasConfigUpdate = true
                        }
                    }
                    1, 5 -> hasSlice = true
                }
            } else {
                val nalType = (nal[0].toInt() shr 1) and 0x3F
                when (nalType) {
                    32 -> {
                        if (lastVps == null || !lastVps!!.contentEquals(nal)) {
                            lastVps = nal
                            hasConfigUpdate = true
                        }
                    }
                    33 -> {
                        if (lastSps == null || !lastSps!!.contentEquals(nal)) {
                            lastSps = nal
                            hasConfigUpdate = true
                        }
                    }
                    34 -> {
                        if (lastPps == null || !lastPps!!.contentEquals(nal)) {
                            lastPps = nal
                            hasConfigUpdate = true
                        }
                    }
                    in 0..21 -> hasSlice = true
                }
            }
        }

        if (codec == null || hasConfigUpdate) {
            if (!ensureConfigured(isHevc)) {
                return null
            }
        }

        if (!hasSlice) return null

        val activeCodec = codec ?: return null
        val inIdx = activeCodec.dequeueInputBuffer(15_000)
        if (inIdx >= 0) {
            val inBuf = activeCodec.getInputBuffer(inIdx)
            if (inBuf != null) {
                inBuf.clear()
                inBuf.put(annexBData, 0, minOf(annexBData.size, inBuf.capacity()))
                ptsUs += 40_000
                activeCodec.queueInputBuffer(
                    inIdx,
                    0,
                    minOf(annexBData.size, inBuf.capacity()),
                    ptsUs,
                    0
                )
            }
        }

        val info = MediaCodec.BufferInfo()
        var latestJpeg: ByteArray? = null

        for (attempt in 0 until 4) {
            val outIdx = activeCodec.dequeueOutputBuffer(info, if (attempt == 0) 20_000 else 2_000)
            if (outIdx >= 0) {
                try {
                    if (info.size > 0) {
                        val image = activeCodec.getOutputImage(outIdx)
                        if (image != null) {
                            latestJpeg = imageYuv420ToJpeg(image)
                            image.close()
                        }
                    }
                } finally {
                    activeCodec.releaseOutputBuffer(outIdx, false)
                }
            } else if (outIdx == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                continue
            } else {
                break
            }
        }

        return latestJpeg
    }

    private fun ensureConfigured(isHevc: Boolean): Boolean {
        val sps = lastSps ?: return false
        val pps = lastPps ?: return false
        val vps = lastVps
        if (isHevc && vps == null) return false

        resetKeepConfig(sps, pps, vps)

        val mime = if (isHevc) MediaFormat.MIMETYPE_VIDEO_HEVC else MediaFormat.MIMETYPE_VIDEO_AVC
        val format = MediaFormat.createVideoFormat(mime, 1280, 720)
        if (!isHevc) {
            format.setByteBuffer("csd-0", ByteBuffer.wrap(withStartCode(sps)))
            format.setByteBuffer("csd-1", ByteBuffer.wrap(withStartCode(pps)))
        } else {
            val combined = ByteArrayOutputStream()
            combined.write(withStartCode(vps!!))
            combined.write(withStartCode(sps))
            combined.write(withStartCode(pps))
            format.setByteBuffer("csd-0", ByteBuffer.wrap(combined.toByteArray()))
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            format.setInteger(MediaFormat.KEY_LOW_LATENCY, 1)
        }

        return try {
            val newCodec = MediaCodec.createDecoderByType(mime)
            newCodec.configure(format, null, null, 0)
            newCodec.start()
            codec = newCodec
            configuredHevc = isHevc
            true
        } catch (_: Throwable) {
            codec = null
            false
        }
    }

    private fun resetKeepConfig(sps: ByteArray, pps: ByteArray, vps: ByteArray?) {
        try {
            codec?.stop()
        } catch (_: Throwable) {
        }
        try {
            codec?.release()
        } catch (_: Throwable) {
        }
        codec = null
        lastSps = sps
        lastPps = pps
        lastVps = vps
    }

    private fun withStartCode(nal: ByteArray): ByteArray {
        val out = ByteArray(4 + nal.size)
        out[0] = 0
        out[1] = 0
        out[2] = 0
        out[3] = 1
        System.arraycopy(nal, 0, out, 4, nal.size)
        return out
    }

    private fun splitAnnexBNalUnits(data: ByteArray): List<ByteArray> {
        val units = mutableListOf<ByteArray>()
        var i = 0
        var nalStart = -1
        while (i < data.size) {
            val is4 = i + 3 < data.size &&
                data[i] == 0.toByte() &&
                data[i + 1] == 0.toByte() &&
                data[i + 2] == 0.toByte() &&
                data[i + 3] == 1.toByte()
            val is3 = !is4 &&
                i + 2 < data.size &&
                data[i] == 0.toByte() &&
                data[i + 1] == 0.toByte() &&
                data[i + 2] == 1.toByte()

            if (is4 || is3) {
                if (nalStart in 0 until i) {
                    units.add(data.copyOfRange(nalStart, i))
                }
                val scLen = if (is4) 4 else 3
                nalStart = i + scLen
                i += scLen
            } else {
                i++
            }
        }
        if (nalStart in 0 until data.size) {
            units.add(data.copyOfRange(nalStart, data.size))
        }
        return units
    }

    private fun imageYuv420ToJpeg(image: Image): ByteArray? {
        val width = image.width
        val height = image.height
        if (width <= 0 || height <= 0 || image.planes.size < 3) return null

        val yPlane = image.planes[0]
        val uPlane = image.planes[1]
        val vPlane = image.planes[2]

        val ySize = width * height
        val nv21 = ByteArray(ySize + ySize / 2)

        // Copia plano Y respeitando rowStride
        val yBuf = yPlane.buffer.duplicate().apply { clear() }
        val yRowStride = yPlane.rowStride
        val yPixelStride = yPlane.pixelStride
        var dstPos = 0
        for (row in 0 until height) {
            val rowOffset = row * yRowStride
            if (yPixelStride == 1 && rowOffset + width <= yBuf.limit()) {
                yBuf.position(rowOffset)
                yBuf.get(nv21, dstPos, width)
                dstPos += width
            } else {
                for (col in 0 until width) {
                    val idx = rowOffset + col * yPixelStride
                    nv21[dstPos++] = if (idx < yBuf.limit()) yBuf.get(idx) else 0
                }
            }
        }

        // Copia planos V e U intercalados (NV21 = VU)
        val uBuf = uPlane.buffer.duplicate().apply { clear() }
        val vBuf = vPlane.buffer.duplicate().apply { clear() }
        val uRowStride = uPlane.rowStride
        val vRowStride = vPlane.rowStride
        val uPixelStride = uPlane.pixelStride
        val vPixelStride = vPlane.pixelStride
        val chromaHeight = height / 2
        val chromaWidth = width / 2

        for (row in 0 until chromaHeight) {
            val uRowOffset = row * uRowStride
            val vRowOffset = row * vRowStride
            for (col in 0 until chromaWidth) {
                val vIdx = vRowOffset + col * vPixelStride
                val uIdx = uRowOffset + col * uPixelStride
                nv21[dstPos++] = if (vIdx < vBuf.limit()) vBuf.get(vIdx) else 128.toByte()
                nv21[dstPos++] = if (uIdx < uBuf.limit()) uBuf.get(uIdx) else 128.toByte()
            }
        }

        val out = ByteArrayOutputStream()
        val yuv = YuvImage(nv21, ImageFormat.NV21, width, height, null)
        yuv.compressToJpeg(Rect(0, 0, width, height), 80, out)
        return out.toByteArray()
    }
}
