package com.skyfly.l900.skyfly_l900

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.ImageFormat
import android.graphics.Paint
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
import com.google.android.gms.tasks.Tasks
import com.google.mlkit.common.model.LocalModel
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.face.Face
import com.google.mlkit.vision.face.FaceDetection
import com.google.mlkit.vision.face.FaceDetector
import com.google.mlkit.vision.face.FaceDetectorOptions
import com.google.mlkit.vision.face.FaceLandmark
import com.google.mlkit.vision.objects.ObjectDetection
import com.google.mlkit.vision.objects.ObjectDetector
import com.google.mlkit.vision.objects.custom.CustomObjectDetectorOptions
import com.google.mlkit.vision.pose.Pose
import com.google.mlkit.vision.pose.PoseDetection
import com.google.mlkit.vision.pose.PoseDetector
import com.google.mlkit.vision.pose.defaults.PoseDetectorOptions
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.net.Inet4Address
import java.nio.ByteBuffer
import java.util.Collections
import java.util.concurrent.Executors
import kotlin.math.abs
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sqrt

class MainActivity : FlutterActivity() {
    private val wifiChannelName = "com.skyfly.l900/wifi"
    private val videoChannelName = "com.skyfly.l900/video_decoder"
    private val bodyChannelName = "com.skyfly.l900/body_tracker"
    private val alertsChannelName = "com.skyfly.l900/alerts"

    private var boundNetwork: Network? = null
    private val trackedWifiNetworks: MutableSet<Network> =
        Collections.synchronizedSet(mutableSetOf())
    private var wifiCallback: ConnectivityManager.NetworkCallback? = null

    private val mainHandler = Handler(Looper.getMainLooper())
    private val videoExecutor = Executors.newSingleThreadExecutor()
    private val visionExecutor = Executors.newSingleThreadExecutor()
    private val annexBDecoder = AndroidAnnexBDecoder()

    private val customObjectDetector: ObjectDetector by lazy {
        val localModel = LocalModel.Builder()
            .setAssetFilePath("efficientdet_lite0.tflite")
            .build()
        val opts = CustomObjectDetectorOptions.Builder(localModel)
            .setDetectorMode(CustomObjectDetectorOptions.STREAM_MODE)
            .enableMultipleObjects()
            .enableClassification()
            .setClassificationConfidenceThreshold(0.32f)
            .setMaxPerObjectLabelCount(1)
            .build()
        ObjectDetection.getClient(opts)
    }

    private val faceDetector: FaceDetector by lazy {
        val opts = FaceDetectorOptions.Builder()
            .setPerformanceMode(FaceDetectorOptions.PERFORMANCE_MODE_FAST)
            .setLandmarkMode(FaceDetectorOptions.LANDMARK_MODE_ALL)
            .setMinFaceSize(0.05f)
            .build()
        FaceDetection.getClient(opts)
    }

    private val primaryPoseDetector: PoseDetector by lazy {
        val opts = PoseDetectorOptions.Builder()
            .setDetectorMode(PoseDetectorOptions.STREAM_MODE)
            .build()
        PoseDetection.getClient(opts)
    }

    private val secondaryPoseDetector: PoseDetector by lazy {
        val opts = PoseDetectorOptions.Builder()
            .setDetectorMode(PoseDetectorOptions.SINGLE_IMAGE_MODE)
            .build()
        PoseDetection.getClient(opts)
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        registerWifiTracker()
    }

    override fun onDestroy() {
        unregisterWifiTracker()
        videoExecutor.execute { annexBDecoder.reset() }
        videoExecutor.shutdown()
        visionExecutor.execute {
            try {
                customObjectDetector.close()
                faceDetector.close()
                primaryPoseDetector.close()
                secondaryPoseDetector.close()
            } catch (_: Throwable) {
            }
        }
        visionExecutor.shutdown()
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

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, bodyChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "detectBodies" -> {
                        val bytes = call.argument<ByteArray>("data")
                        if (bytes == null || bytes.isEmpty()) {
                            result.success(emptyList<Map<String, Any>>())
                            return@setMethodCallHandler
                        }
                        visionExecutor.execute {
                            val boxes = try {
                                detectBodiesAndVehicles(bytes)
                            } catch (_: Throwable) {
                                emptyList()
                            }
                            mainHandler.post { result.success(boxes) }
                        }
                    }
                    else -> result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, alertsChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "showFlightAlert" -> {
                        val title = call.argument<String>("title") ?: "Aviso de voo"
                        val body = call.argument<String>("body") ?: ""
                        val critical = call.argument<Boolean>("critical") ?: false
                        val askRth = call.argument<Boolean>("askRth") ?: false
                        showFlightAlert(title, body, critical, askRth)
                        result.success(true)
                    }
                    "cancelAlerts" -> {
                        try {
                            notificationManager.cancelAll()
                        } catch (_: Throwable) {}
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    // ---------------------------------------------------------------------
    // Avisos de voo (zona GEO / vento / bateria) com som e ação de RTH.
    // O app NUNCA aciona o retorno sozinho: a notificação só oferece o botão.
    // ---------------------------------------------------------------------
    private val alertChannelId = "skyfly_flight_alerts"
    private val alertChannelNameText = "Alertas de Voo SkyFly"
    private val notificationManager: NotificationManager by lazy {
        getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
    }
    private var alertId = 1000

    private fun ensureAlertChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(
                alertChannelId,
                alertChannelNameText,
                NotificationManager.IMPORTANCE_HIGH,
            ).apply {
                description = "Zonas GEO, vento forte, bateria para RTH e limites de voo"
                enableVibration(true)
                enableLights(true)
                setSound(
                    android.provider.Settings.System.DEFAULT_NOTIFICATION_URI,
                    android.media.AudioAttributes.Builder()
                        .setUsage(android.media.AudioAttributes.USAGE_NOTIFICATION)
                        .build(),
                )
            }
            notificationManager.createNotificationChannel(channel)
        }
    }

    private fun showFlightAlert(
        title: String,
        body: String,
        critical: Boolean,
        askRth: Boolean,
    ) {
        try {
            ensureAlertChannel()
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
                checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS) !=
                PackageManager.PERMISSION_GRANTED
            ) {
                requestPermissions(
                    arrayOf(android.Manifest.permission.POST_NOTIFICATIONS),
                    7012,
                )
            }

            val openIntent = Intent(this, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
                putExtra("skyfly_action", if (askRth) "rth_prompt" else "alert")
            }
            val pending = PendingIntent.getActivity(
                this,
                alertId,
                openIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )

            val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                Notification.Builder(this, alertChannelId)
            } else {
                @Suppress("DEPRECATION")
                Notification.Builder(this).setDefaults(Notification.DEFAULT_ALL)
            }

            builder
                .setContentTitle(title)
                .setContentText(body)
                .setStyle(Notification.BigTextStyle().bigText(body))
                .setSmallIcon(android.R.drawable.ic_dialog_alert)
                .setAutoCancel(true)
                .setContentIntent(pending)
                .setPriority(
                    if (critical) Notification.PRIORITY_MAX else Notification.PRIORITY_HIGH,
                )
                .setCategory(
                    if (critical) Notification.CATEGORY_ALARM else Notification.CATEGORY_STATUS,
                )
                .setVibrate(
                    if (critical) longArrayOf(0, 320, 160, 320, 160, 320)
                    else longArrayOf(0, 220, 120, 220),
                )

            if (askRth) {
                builder.addAction(
                    Notification.Action.Builder(
                        android.R.drawable.ic_menu_rotate,
                        "Acionar RTH",
                        pending,
                    ).build(),
                )
            }

            notificationManager.notify(alertId++, builder.build())
        } catch (_: Throwable) {}
    }

    private data class RawTarget(
        val category: String,
        val x: Double,
        val y: Double,
        val w: Double,
        val h: Double,
        val confidence: Double,
    )

    private data class FaceSigCandidate(
        val nx: Double,
        val ny: Double,
        val nw: Double,
        val nh: Double,
        val geom: List<Double>,
    )

    private fun detectBodiesAndVehicles(jpegBytes: ByteArray): List<Map<String, Any>> {
        val rawBmp = BitmapFactory.decodeByteArray(jpegBytes, 0, jpegBytes.size) ?: return emptyList()
        val maxDim = max(rawBmp.width, rawBmp.height)
        val bmp = if (maxDim > 640) {
            val scale = 640f / maxDim
            val w = max(64, (rawBmp.width * scale).toInt())
            val h = max(64, (rawBmp.height * scale).toInt())
            Bitmap.createScaledBitmap(rawBmp, w, h, true).also {
                if (it !== rawBmp) rawBmp.recycle()
            }
        } else {
            rawBmp
        }

        try {
            val w = bmp.width.toDouble()
            val h = bmp.height.toDouble()
            if (w <= 0 || h <= 0) return emptyList()

            val inputImg = InputImage.fromBitmap(bmp, 0)
            val objTask = customObjectDetector.process(inputImg)
            val faceTask = faceDetector.process(inputImg)
            Tasks.await(Tasks.whenAllComplete(objTask, faceTask))

            val rawTargets = mutableListOf<RawTarget>()

            // 1. Pessoas e Veículos via EfficientDet-Lite0 COCO
            if (objTask.isSuccessful) {
                val detected = objTask.result ?: emptyList()
                for (obj in detected) {
                    val label = obj.labels.maxByOrNull { it.confidence } ?: continue
                    val text = label.text.lowercase()
                    val cat = when {
                        text == "person" -> "person"
                        text == "car" || text == "truck" || text == "bus" || text == "motorcycle" -> "car"
                        else -> null
                    } ?: continue
                    val bb = obj.boundingBox
                    val nx = (bb.left / w).coerceIn(0.0, 0.96)
                    val ny = (bb.top / h).coerceIn(0.0, 0.96)
                    val nw = (bb.width() / w).coerceIn(0.04, 1.0 - nx)
                    val nh = (bb.height() / h).coerceIn(0.06, 1.0 - ny)
                    rawTargets.add(
                        RawTarget(
                            category = cat,
                            x = nx,
                            y = ny,
                            w = nw,
                            h = nh,
                            confidence = label.confidence.toDouble(),
                        )
                    )
                }
            }

            // 2. Fallback PoseDetector caso nenhuma pessoa tenha sido achada pelo SSD
            if (rawTargets.none { it.category == "person" }) {
                try {
                    val pose1 = Tasks.await(primaryPoseDetector.process(inputImg))
                    val box1 = extractPoseTarget(pose1, w, h)
                    if (box1 != null) {
                        rawTargets.add(box1)
                        val masked = bmp.copy(Bitmap.Config.ARGB_8888, true)
                        if (masked != null) {
                            val canvas = Canvas(masked)
                            val paint = Paint().apply { color = Color.BLACK }
                            canvas.drawRect(
                                (box1.x * w).toFloat(),
                                (box1.y * h).toFloat(),
                                ((box1.x + box1.w) * w).toFloat(),
                                ((box1.y + box1.h) * h).toFloat(),
                                paint
                            )
                            try {
                                val pose2 = Tasks.await(
                                    secondaryPoseDetector.process(InputImage.fromBitmap(masked, 0))
                                )
                                val box2 = extractPoseTarget(pose2, w, h)
                                if (box2 != null) rawTargets.add(box2)
                            } finally {
                                masked.recycle()
                            }
                        }
                    }
                } catch (_: Throwable) {
                }
            }

            // 3. Rostos detectados para assinatura facial de pessoas
            val faceCands = mutableListOf<FaceSigCandidate>()
            if (faceTask.isSuccessful) {
                val faces = faceTask.result ?: emptyList()
                for (f in faces) {
                    val fb = f.boundingBox
                    val fw = max(1.0, fb.width().toDouble())
                    val fh = max(1.0, fb.height().toDouble())
                    val nx = (fb.left / w).coerceIn(0.0, 0.98)
                    val ny = (fb.top / h).coerceIn(0.0, 0.98)
                    val nw = (fw / w).coerceIn(0.01, 1.0 - nx)
                    val nh = (fh / h).coerceIn(0.01, 1.0 - ny)
                    val aspect = (fw / fh).coerceIn(0.4, 2.0)

                    var eyeSpan = 0.42
                    var eyeMouth = 0.32
                    val le = f.getLandmark(FaceLandmark.LEFT_EYE)?.position
                    val re = f.getLandmark(FaceLandmark.RIGHT_EYE)?.position
                    val mb = f.getLandmark(FaceLandmark.MOUTH_BOTTOM)?.position
                    if (le != null && re != null) {
                        eyeSpan = hypot((re.x - le.x).toDouble(), (re.y - le.y).toDouble()) / fw
                        if (mb != null) {
                            val eyeMidY = (le.y + re.y) * 0.5
                            eyeMouth = abs(mb.y - eyeMidY) / fh
                        }
                    }
                    faceCands.add(
                        FaceSigCandidate(
                            nx = nx,
                            ny = ny,
                            nw = nw,
                            nh = nh,
                            geom = listOf(eyeSpan, eyeMouth, aspect),
                        )
                    )
                }
            }

            // 4. Monta resposta com assinatura facial + cores
            val out = mutableListOf<Map<String, Any>>()
            for (t in rawTargets) {
                var matchedFace: FaceSigCandidate? = null
                if (t.category == "person") {
                    for (fc in faceCands) {
                        val fcx = fc.nx + fc.nw * 0.5
                        val fcy = fc.ny + fc.nh * 0.5
                        if (fcx >= t.x && fcx <= t.x + t.w &&
                            fcy >= t.y && fcy <= t.y + t.h * 0.62
                        ) {
                            matchedFace = fc
                            break
                        }
                    }
                }
                val sig = buildSignature(bmp, t, matchedFace)
                val map = mutableMapOf<String, Any>(
                    "x" to t.x,
                    "y" to t.y,
                    "w" to t.w,
                    "h" to t.h,
                    "confidence" to t.confidence,
                    "category" to t.category,
                    "faceSig" to sig,
                    "hasFace" to (matchedFace != null),
                )
                if (matchedFace != null) {
                    map["fx"] = matchedFace.nx
                    map["fy"] = matchedFace.ny
                    map["fw"] = matchedFace.nw
                    map["fh"] = matchedFace.nh
                }
                out.add(map)
            }
            return out
        } finally {
            bmp.recycle()
        }
    }

    private fun extractPoseTarget(pose: Pose, imgW: Double, imgH: Double): RawTarget? {
        val visible = pose.allPoseLandmarks.filter { it.inFrameLikelihood >= 0.45f }
        if (visible.size < 4) return null

        var minX = Double.MAX_VALUE
        var minY = Double.MAX_VALUE
        var maxX = 0.0
        var maxY = 0.0
        var confSum = 0.0

        for (lm in visible) {
            val lx = lm.position.x.toDouble().coerceIn(0.0, imgW)
            val ly = lm.position.y.toDouble().coerceIn(0.0, imgH)
            if (lx < minX) minX = lx
            if (ly < minY) minY = ly
            if (lx > maxX) maxX = lx
            if (ly > maxY) maxY = ly
            confSum += lm.inFrameLikelihood.toDouble()
        }

        val rawW = (maxX - minX).coerceAtLeast(imgW * 0.06)
        val rawH = (maxY - minY).coerceAtLeast(imgH * 0.10)
        val padX = rawW * 0.22
        val padTop = rawH * 0.16
        val padBot = rawH * 0.10

        val nx = ((minX - padX) / imgW).coerceIn(0.0, 0.96)
        val ny = ((minY - padTop) / imgH).coerceIn(0.0, 0.96)
        val nRight = ((maxX + padX) / imgW).coerceIn(nx + 0.04, 1.0)
        val nBottom = ((maxY + padBot) / imgH).coerceIn(ny + 0.06, 1.0)
        val nw = (nRight - nx).coerceIn(0.04, 1.0)
        val nh = (nBottom - ny).coerceIn(0.06, 1.0)

        return RawTarget(
            category = "person",
            x = nx,
            y = ny,
            w = nw,
            h = nh,
            confidence = (confSum / visible.size).coerceIn(0.0, 1.0),
        )
    }

    private fun sampleAvgRgb(
        bmp: Bitmap,
        nx: Double,
        ny: Double,
        nw: Double,
        nh: Double,
    ): DoubleArray {
        val bw = bmp.width
        val bh = bmp.height
        val x0 = (nx * bw).toInt().coerceIn(0, bw - 1)
        val y0 = (ny * bh).toInt().coerceIn(0, bh - 1)
        val x1 = ((nx + nw) * bw).toInt().coerceIn(x0 + 1, bw)
        val y1 = ((ny + nh) * bh).toInt().coerceIn(y0 + 1, bh)
        val stepX = max(1, (x1 - x0) / 5)
        val stepY = max(1, (y1 - y0) / 5)
        var r = 0.0
        var g = 0.0
        var b = 0.0
        var cnt = 0.0
        var py = y0
        while (py < y1) {
            var px = x0
            while (px < x1) {
                val p = bmp.getPixel(px, py)
                r += ((p shr 16) and 0xFF) / 255.0
                g += ((p shr 8) and 0xFF) / 255.0
                b += (p and 0xFF) / 255.0
                cnt += 1.0
                px += stepX
            }
            py += stepY
        }
        if (cnt <= 0.0) return doubleArrayOf(0.5, 0.5, 0.5)
        return doubleArrayOf(r / cnt, g / cnt, b / cnt)
    }

    private fun buildSignature(
        bmp: Bitmap,
        t: RawTarget,
        face: FaceSigCandidate?,
    ): List<Double> {
        val vec = DoubleArray(12)
        if (face != null) {
            vec[0] = face.geom[0]
            vec[1] = face.geom[1]
            vec[2] = face.geom[2]
            val rgb = sampleAvgRgb(
                bmp,
                face.nx + face.nw * 0.2,
                face.ny + face.nh * 0.2,
                face.nw * 0.6,
                face.nh * 0.6,
            )
            vec[3] = rgb[0]
            vec[4] = rgb[1]
            vec[5] = rgb[2]
        } else {
            val rgb = sampleAvgRgb(bmp, t.x + t.w * 0.25, t.y + t.h * 0.04, t.w * 0.5, t.h * 0.20)
            vec[3] = rgb[0]
            vec[4] = rgb[1]
            vec[5] = rgb[2]
        }
        val uRgb = sampleAvgRgb(bmp, t.x + t.w * 0.20, t.y + t.h * 0.24, t.w * 0.60, t.h * 0.28)
        vec[6] = uRgb[0]
        vec[7] = uRgb[1]
        vec[8] = uRgb[2]
        val lRgb = sampleAvgRgb(bmp, t.x + t.w * 0.20, t.y + t.h * 0.54, t.w * 0.60, t.h * 0.28)
        vec[9] = lRgb[0]
        vec[10] = lRgb[1]
        vec[11] = lRgb[2]

        var sumSq = 0.0
        for (v in vec) sumSq += v * v
        val norm = sqrt(sumSq)
        if (norm > 1e-6) {
            for (i in vec.indices) vec[i] /= norm
        }
        return vec.toList()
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
