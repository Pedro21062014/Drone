import CoreImage
import CoreMedia
import CoreML
import CoreVideo
import Flutter
import UserNotifications
import UIKit
import VideoToolbox
import Vision

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private let decoderQueue = DispatchQueue(label: "com.skyfly.l900.video_decoder")
  private let visionQueue = DispatchQueue(label: "com.skyfly.l900.body_tracker")
  private let videoDecoder = IosAnnexBDecoder()
  private lazy var yoloVisionModel: VNCoreMLModel? = Self.loadYoloVisionModel()

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)

    let videoChannel = FlutterMethodChannel(
      name: "com.skyfly.l900/video_decoder",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )

    let bodyChannel = FlutterMethodChannel(
      name: "com.skyfly.l900/body_tracker",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )

    bodyChannel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result([])
        return
      }
      if call.method == "detectBodies",
         let args = call.arguments as? [String: Any],
         let typedData = args["data"] as? FlutterStandardTypedData {
        let imgData = typedData.data
        self.visionQueue.async {
          let boxes = Self.detectBodiesAndVehicles(
            in: imgData,
            yoloModel: self.yoloVisionModel
          )
          DispatchQueue.main.async {
            result(boxes)
          }
        }
      } else {
        result(FlutterMethodNotImplemented)
      }
    }

    videoChannel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(nil)
        return
      }
      switch call.method {
      case "decodeAnnexB":
        guard let args = call.arguments as? [String: Any],
              let typedData = args["data"] as? FlutterStandardTypedData else {
          result(nil)
          return
        }
        let isHevc = (args["isHevc"] as? Bool) ?? false
        let rawBytes = typedData.data
        self.decoderQueue.async {
          let jpegData = self.videoDecoder.decodeFrame(rawBytes, isHevc: isHevc)
          DispatchQueue.main.async {
            if let jpegData = jpegData {
              result(FlutterStandardTypedData(bytes: jpegData))
            } else {
              result(nil)
            }
          }
        }
      case "reset":
        self.decoderQueue.async {
          self.videoDecoder.reset()
          DispatchQueue.main.async {
            result(true)
          }
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    // Avisos de voo (zona GEO / vento / bateria) — notificação local com som.
    // IMPORTANTE: o app nunca aciona o retorno sozinho; o alerta apenas pede
    // que o piloto toque em "Acionar RTH".
    let alertsChannel = FlutterMethodChannel(
      name: "com.skyfly.l900/alerts",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    alertsChannel.setMethodCallHandler { call, result in
      switch call.method {
      case "showFlightAlert":
        let args = call.arguments as? [String: Any] ?? [:]
        let title = args["title"] as? String ?? "Aviso de voo"
        let body = args["body"] as? String ?? ""
        let critical = args["critical"] as? Bool ?? false
        let askRth = args["askRth"] as? Bool ?? false
        Self.postFlightAlert(
          title: title,
          body: body,
          critical: critical,
          askRth: askRth
        )
        result(true)
      case "cancelAlerts":
        UNUserNotificationCenter.current().removeAllDeliveredNotifications()
        result(true)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private static func postFlightAlert(
    title: String,
    body: String,
    critical: Bool,
    askRth: Bool
  ) {
    let center = UNUserNotificationCenter.current()
    center.requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
      guard granted else { return }
      let content = UNMutableNotificationContent()
      content.title = title
      content.body = body
      content.sound = critical
        ? UNNotificationSound.defaultCritical
        : UNNotificationSound.default
      if #available(iOS 15.0, *) {
        content.interruptionLevel = critical ? .timeSensitive : .active
      }
      content.categoryIdentifier = askRth ? "SKYFLY_RTH" : "SKYFLY_ALERT"

      let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 0.2, repeats: false)
      let request = UNNotificationRequest(
        identifier: "skyfly_alert_\(UUID().uuidString)",
        content: content,
        trigger: trigger
      )
      center.add(request, withCompletionHandler: nil)
    }
  }

  private static func loadYoloVisionModel() -> VNCoreMLModel? {
    let config = MLModelConfiguration()
    config.computeUnits = .all
    if let compiledUrl = Bundle.main.url(
      forResource: "YOLOv3TinyInt8LUT",
      withExtension: "mlmodelc"
    ), let mlModel = try? MLModel(contentsOf: compiledUrl, configuration: config) {
      return try? VNCoreMLModel(for: mlModel)
    }

    guard let rawUrl = Bundle.main.url(
      forResource: "YOLOv3TinyInt8LUT",
      withExtension: "mlmodel"
    ) else {
      return nil
    }

    let fm = FileManager.default
    if let appSup = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
      try? fm.createDirectory(at: appSup, withIntermediateDirectories: true)
      let cachedCompiled = appSup.appendingPathComponent("YOLOv3TinyInt8LUT.mlmodelc")
      if fm.fileExists(atPath: cachedCompiled.path),
         let mlModel = try? MLModel(contentsOf: cachedCompiled, configuration: config) {
        return try? VNCoreMLModel(for: mlModel)
      }
      if let tempCompiled = try? MLModel.compileModel(at: rawUrl) {
        try? fm.removeItem(at: cachedCompiled)
        try? fm.copyItem(at: tempCompiled, to: cachedCompiled)
        let loadUrl = fm.fileExists(atPath: cachedCompiled.path) ? cachedCompiled : tempCompiled
        if let mlModel = try? MLModel(contentsOf: loadUrl, configuration: config) {
          return try? VNCoreMLModel(for: mlModel)
        }
      }
    }
    if let tempCompiled = try? MLModel.compileModel(at: rawUrl),
       let mlModel = try? MLModel(contentsOf: tempCompiled, configuration: config) {
      return try? VNCoreMLModel(for: mlModel)
    }
    return nil
  }

  private struct RawDetectedTarget {
    let category: String // "person" or "car"
    let x: Double
    let y: Double
    let w: Double
    let h: Double
    let confidence: Double
  }

  private struct FaceCandidate {
    let rectTopLeft: CGRect
    let geomRatios: [Double]
  }

  private static func detectBodiesAndVehicles(
    in jpegData: Data,
    yoloModel: VNCoreMLModel?
  ) -> [[String: Any]] {
    guard let image = UIImage(data: jpegData),
          let cgImage = image.cgImage else {
      return []
    }

    let humanReq = VNDetectHumanRectanglesRequest()
    if #available(iOS 15.0, *) {
      humanReq.upperBodyOnly = false
    }
    let faceReq = VNDetectFaceLandmarksRequest()

    var requests: [VNRequest] = [humanReq, faceReq]
    var yoloReq: VNCoreMLRequest?
    if let yolo = yoloModel {
      let req = VNCoreMLRequest(model: yolo)
      req.imageCropAndScaleOption = .scaleFill
      yoloReq = req
      requests.append(req)
    }

    let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
    var rawTargets: [RawDetectedTarget] = []
    var faces: [FaceCandidate] = []

    do {
      try handler.perform(requests)

      // 1. Corpos humanos do Vision
      if let obs = humanReq.results {
        for item in obs where item.confidence >= 0.35 {
          let r = convertVisionRect(item.boundingBox)
          rawTargets.append(RawDetectedTarget(
            category: "person",
            x: Double(r.origin.x),
            y: Double(r.origin.y),
            w: Double(r.size.width),
            h: Double(r.size.height),
            confidence: Double(item.confidence)
          ))
        }
      }

      // 2. Pessoas e carros via CoreML YOLOv3Tiny
      if let yResults = yoloReq?.results as? [VNRecognizedObjectObservation] {
        for obj in yResults {
          guard let topLabel = obj.labels.first else { continue }
          let id = topLabel.identifier.lowercased()
          let conf = Double(topLabel.confidence)
          if conf < 0.32 { continue }
          let category: String?
          if id == "person" {
            category = "person"
          } else if id == "car" || id == "truck" || id == "bus" || id == "motorbike" || id == "motorcycle" {
            category = "car"
          } else {
            category = nil
          }
          guard let cat = category else { continue }
          let r = convertVisionRect(obj.boundingBox)
          rawTargets.append(RawDetectedTarget(
            category: cat,
            x: Double(r.origin.x),
            y: Double(r.origin.y),
            w: Double(r.size.width),
            h: Double(r.size.height),
            confidence: conf
          ))
        }
      }

      // 3. Fallback PoseRequest caso nenhuma pessoa tenha sido achada
      if !rawTargets.contains(where: { $0.category == "person" }),
         #available(iOS 14.0, *) {
        let poseReq = VNDetectHumanBodyPoseRequest()
        try? handler.perform([poseReq])
        if let poses = poseReq.results {
          for pose in poses {
            guard let pts = try? pose.recognizedPoints(.all) else { continue }
            let valid = pts.values.filter { $0.confidence >= 0.35 }
            guard valid.count >= 4 else { continue }
            var minX = 1.0, maxX = 0.0, minY = 1.0, maxY = 0.0, confSum = 0.0
            for pt in valid {
              let px = max(0.0, min(1.0, Double(pt.location.x)))
              let py = max(0.0, min(1.0, 1.0 - Double(pt.location.y)))
              minX = min(minX, px)
              maxX = max(maxX, px)
              minY = min(minY, py)
              maxY = max(maxY, py)
              confSum += Double(pt.confidence)
            }
            let rw = max(0.06, maxX - minX)
            let rh = max(0.10, maxY - minY)
            let lx = max(0.0, minX - rw * 0.22)
            let ty = max(0.0, minY - rh * 0.16)
            let rx = min(1.0, maxX + rw * 0.22)
            let by = min(1.0, maxY + rh * 0.10)
            rawTargets.append(RawDetectedTarget(
              category: "person",
              x: lx,
              y: ty,
              w: max(0.05, rx - lx),
              h: max(0.08, by - ty),
              confidence: confSum / Double(valid.count)
            ))
          }
        }
      }

      // 4. Rostos detectados para assinatura facial de pessoas
      if let faceObs = faceReq.results {
        for f in faceObs where f.confidence >= 0.35 {
          let fr = convertVisionRect(f.boundingBox)
          let aspect = Double(fr.width / max(0.001, fr.height))
          var eyeSpan = 0.42
          var noseMouth = 0.32
          if let lm = f.landmarks,
             let le = lm.leftEye?.normalizedPoints, !le.isEmpty,
             let re = lm.rightEye?.normalizedPoints, !re.isEmpty {
            let lx = le.map { Double($0.x) }.reduce(0, +) / Double(le.count)
            let ly = le.map { Double($0.y) }.reduce(0, +) / Double(le.count)
            let rx = re.map { Double($0.x) }.reduce(0, +) / Double(re.count)
            let ry = re.map { Double($0.y) }.reduce(0, +) / Double(re.count)
            eyeSpan = hypot(rx - lx, ry - ly)
            if let ol = lm.outerLips?.normalizedPoints, !ol.isEmpty {
              let my = ol.map { Double($0.y) }.reduce(0, +) / Double(ol.count)
              noseMouth = abs((ly + ry) * 0.5 - my)
            }
          }
          faces.append(FaceCandidate(
            rectTopLeft: fr,
            geomRatios: [eyeSpan, noseMouth, aspect]
          ))
        }
      }
    } catch {
      return []
    }

    // Deduplica caixas da mesma categoria por IoU >= 0.45
    let deduped = deduplicateTargets(rawTargets)
    let thumb = makeThumbRgba(cgImage: cgImage, width: 160, height: 90)

    var out: [[String: Any]] = []
    for t in deduped {
      var matchedFace: FaceCandidate?
      if t.category == "person" {
        let upperZone = CGRect(x: t.x, y: t.y, width: t.w, height: t.h * 0.62)
        for f in faces {
          let fc = CGPoint(x: f.rectTopLeft.midX, y: f.rectTopLeft.midY)
          if upperZone.contains(fc) {
            matchedFace = f
            break
          }
        }
      }

      let sig = computeSignature(
        target: t,
        face: matchedFace,
        thumb: thumb,
        thumbW: 160,
        thumbH: 90
      )

      var entry: [String: Any] = [
        "x": t.x,
        "y": t.y,
        "w": t.w,
        "h": t.h,
        "confidence": t.confidence,
        "category": t.category,
        "faceSig": sig,
        "hasFace": matchedFace != nil,
      ]
      if let mf = matchedFace {
        entry["fx"] = Double(mf.rectTopLeft.origin.x)
        entry["fy"] = Double(mf.rectTopLeft.origin.y)
        entry["fw"] = Double(mf.rectTopLeft.size.width)
        entry["fh"] = Double(mf.rectTopLeft.size.height)
      }
      out.append(entry)
    }
    return out
  }

  private static func convertVisionRect(_ bb: CGRect) -> CGRect {
    let topY = max(0.0, min(0.96, 1.0 - (bb.origin.y + bb.size.height)))
    let leftX = max(0.0, min(0.96, bb.origin.x))
    let w = max(0.04, min(1.0 - leftX, bb.size.width))
    let h = max(0.06, min(1.0 - topY, bb.size.height))
    return CGRect(x: leftX, y: topY, width: w, height: h)
  }

  private static func deduplicateTargets(_ list: [RawDetectedTarget]) -> [RawDetectedTarget] {
    let sorted = list.sorted { $0.confidence > $1.confidence }
    var kept: [RawDetectedTarget] = []
    for cand in sorted {
      let rc = CGRect(x: cand.x, y: cand.y, width: cand.w, height: cand.h)
      let dup = kept.contains { existing in
        if existing.category != cand.category { return false }
        let re = CGRect(x: existing.x, y: existing.y, width: existing.w, height: existing.h)
        let inter = rc.intersection(re)
        if inter.isNull { return false }
        let iArea = inter.width * inter.height
        let uArea = rc.width * rc.height + re.width * re.height - iArea
        return uArea > 0 && (iArea / uArea) >= 0.45
      }
      if !dup {
        kept.append(cand)
      }
    }
    return kept
  }

  private static func makeThumbRgba(cgImage: CGImage, width: Int, height: Int) -> [UInt8]? {
    var buf = [UInt8](repeating: 0, count: width * height * 4)
    guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
          let ctx = CGContext(
            data: &buf,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
          ) else {
      return nil
    }
    ctx.interpolationQuality = .low
    ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
    return buf
  }

  private static func sampleAvgRgb(
    thumb: [UInt8]?,
    tw: Int,
    th: Int,
    rect: CGRect
  ) -> (Double, Double, Double) {
    guard let thumb = thumb else { return (0.5, 0.5, 0.5) }
    let x0 = max(0, min(tw - 1, Int(rect.minX * Double(tw))))
    let x1 = max(x0 + 1, min(tw, Int(rect.maxX * Double(tw))))
    let y0 = max(0, min(th - 1, Int(rect.minY * Double(th))))
    let y1 = max(y0 + 1, min(th, Int(rect.maxY * Double(th))))
    var rSum = 0.0, gSum = 0.0, bSum = 0.0, cnt = 0.0
    for py in y0..<y1 {
      for px in x0..<x1 {
        let idx = (py * tw + px) * 4
        rSum += Double(thumb[idx]) / 255.0
        gSum += Double(thumb[idx + 1]) / 255.0
        bSum += Double(thumb[idx + 2]) / 255.0
        cnt += 1.0
      }
    }
    if cnt <= 0 { return (0.5, 0.5, 0.5) }
    return (rSum / cnt, gSum / cnt, bSum / cnt)
  }

  private static func computeSignature(
    target: RawDetectedTarget,
    face: FaceCandidate?,
    thumb: [UInt8]?,
    thumbW: Int,
    thumbH: Int
  ) -> [Double] {
    var vec = [Double]()
    vec.reserveCapacity(12)
    if let f = face {
      vec.append(contentsOf: f.geomRatios)
      let fr = f.rectTopLeft
      let inner = fr.insetBy(dx: fr.width * 0.2, dy: fr.height * 0.2)
      let rgb = sampleAvgRgb(thumb: thumb, tw: thumbW, th: thumbH, rect: inner)
      vec.append(rgb.0)
      vec.append(rgb.1)
      vec.append(rgb.2)
    } else {
      vec.append(contentsOf: [0.0, 0.0, 0.0])
      let headRect = CGRect(
        x: target.x + target.w * 0.25,
        y: target.y + target.h * 0.04,
        width: target.w * 0.5,
        height: target.h * 0.20
      )
      let rgb = sampleAvgRgb(thumb: thumb, tw: thumbW, th: thumbH, rect: headRect)
      vec.append(rgb.0)
      vec.append(rgb.1)
      vec.append(rgb.2)
    }

    let upperRect = CGRect(
      x: target.x + target.w * 0.20,
      y: target.y + target.h * 0.24,
      width: target.w * 0.60,
      height: target.h * 0.28
    )
    let uRgb = sampleAvgRgb(thumb: thumb, tw: thumbW, th: thumbH, rect: upperRect)
    vec.append(uRgb.0)
    vec.append(uRgb.1)
    vec.append(uRgb.2)

    let lowerRect = CGRect(
      x: target.x + target.w * 0.20,
      y: target.y + target.h * 0.54,
      width: target.w * 0.60,
      height: target.h * 0.28
    )
    let lRgb = sampleAvgRgb(thumb: thumb, tw: thumbW, th: thumbH, rect: lowerRect)
    vec.append(lRgb.0)
    vec.append(lRgb.1)
    vec.append(lRgb.2)

    let norm = sqrt(vec.reduce(0.0) { $0 + $1 * $1 })
    if norm > 1e-6 {
      return vec.map { $0 / norm }
    }
    return vec
  }
}

private final class IosAnnexBDecoder {
  private var session: VTDecompressionSession?
  private var formatDesc: CMVideoFormatDescription?
  private var configuredHevc: Bool = false

  private var lastVps: Data?
  private var lastSps: Data?
  private var lastPps: Data?

  private let ciContext = CIContext(options: [.useSoftwareRenderer: false])

  func reset() {
    if let s = session {
      VTDecompressionSessionWaitForAsynchronousFrames(s)
      VTDecompressionSessionInvalidate(s)
    }
    session = nil
    formatDesc = nil
    lastVps = nil
    lastSps = nil
    lastPps = nil
  }

  func decodeFrame(_ annexB: Data, isHevc: Bool) -> Data? {
    if session != nil && configuredHevc != isHevc {
      reset()
    }

    let nalUnits = splitAnnexBNals(annexB)
    if nalUnits.isEmpty { return nil }

    var configChanged = false
    var sliceNals: [Data] = []

    for nal in nalUnits {
      guard let first = nal.first else { continue }
      if !isHevc {
        let nalType = first & 0x1F
        switch nalType {
        case 7:
          if lastSps != nal {
            lastSps = nal
            configChanged = true
          }
        case 8:
          if lastPps != nal {
            lastPps = nal
            configChanged = true
          }
        case 1, 5:
          sliceNals.append(nal)
        default:
          break
        }
      } else {
        let nalType = (first >> 1) & 0x3F
        switch nalType {
        case 32:
          if lastVps != nal {
            lastVps = nal
            configChanged = true
          }
        case 33:
          if lastSps != nal {
            lastSps = nal
            configChanged = true
          }
        case 34:
          if lastPps != nal {
            lastPps = nal
            configChanged = true
          }
        case 0...21:
          sliceNals.append(nal)
        default:
          break
        }
      }
    }

    if session == nil || configChanged {
      guard configureSession(isHevc: isHevc) else {
        return nil
      }
    }

    guard !sliceNals.isEmpty,
          let activeSession = session,
          let activeFormat = formatDesc else {
      return nil
    }

    // Converte NALUs de Annex-B para AVCC/HVCC (prefixo 4 bytes big-endian)
    var avccData = Data()
    for nal in sliceNals {
      var lenBE = UInt32(nal.count).bigEndian
      withUnsafeBytes(of: &lenBE) { avccData.append(contentsOf: $0) }
      avccData.append(nal)
    }

    var blockBuffer: CMBlockBuffer?
    let allocStatus = CMBlockBufferCreateWithMemoryBlock(
      allocator: kCFAllocatorDefault,
      memoryBlock: nil,
      blockLength: avccData.count,
      blockAllocator: kCFAllocatorDefault,
      customBlockSource: nil,
      offsetToData: 0,
      dataLength: avccData.count,
      flags: 0,
      blockBufferOut: &blockBuffer
    )
    guard allocStatus == noErr, let blockBuf = blockBuffer else {
      return nil
    }

    let replaceStatus = avccData.withUnsafeBytes { rawBuf -> OSStatus in
      guard let base = rawBuf.baseAddress else { return -1 }
      return CMBlockBufferReplaceDataBytes(
        with: base,
        blockBuffer: blockBuf,
        offsetIntoDestination: 0,
        dataLength: avccData.count
      )
    }
    guard replaceStatus == noErr else { return nil }

    var sampleBuffer: CMSampleBuffer?
    var sampleSize = avccData.count
    let sampleStatus = CMSampleBufferCreateReady(
      allocator: kCFAllocatorDefault,
      dataBuffer: blockBuf,
      formatDescription: activeFormat,
      sampleCount: 1,
      sampleTimingEntryCount: 0,
      sampleTimingArray: nil,
      sampleSizeEntryCount: 1,
      sampleSizeArray: &sampleSize,
      sampleBufferOut: &sampleBuffer
    )
    guard sampleStatus == noErr, let sample = sampleBuffer else {
      return nil
    }

    var outputJpeg: Data?
    var infoFlags = VTDecodeInfoFlags()
    let decodeStatus = VTDecompressionSessionDecodeFrame(
      activeSession,
      sampleBuffer: sample,
      flags: [],
      infoFlagsOut: &infoFlags
    ) { [weak self] status, _, imageBuffer, _, _ in
      guard status == noErr, let pixelBuffer = imageBuffer, let self = self else {
        return
      }
      let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
      let colorSpace = ciImage.colorSpace ?? CGColorSpaceCreateDeviceRGB()
      outputJpeg = self.ciContext.jpegRepresentation(
        of: ciImage,
        colorSpace: colorSpace,
        options: [:]
      )
    }

    if decodeStatus != noErr {
      return nil
    }
    return outputJpeg
  }

  private func configureSession(isHevc: Bool) -> Bool {
    guard let sps = lastSps, let pps = lastPps else {
      return false
    }
    if isHevc && lastVps == nil {
      return false
    }

    if let old = session {
      VTDecompressionSessionInvalidate(old)
      session = nil
    }
    formatDesc = nil

    var newDesc: CMVideoFormatDescription?
    let descStatus: OSStatus
    if !isHevc {
      descStatus = sps.withUnsafeBytes { spsRaw -> OSStatus in
        pps.withUnsafeBytes { ppsRaw -> OSStatus in
          guard let spsPtr = spsRaw.baseAddress?.assumingMemoryBound(to: UInt8.self),
                let ppsPtr = ppsRaw.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
            return -1
          }
          let pointers: [UnsafePointer<UInt8>] = [spsPtr, ppsPtr]
          let sizes: [Int] = [sps.count, pps.count]
          return CMVideoFormatDescriptionCreateFromH264ParameterSets(
            allocator: kCFAllocatorDefault,
            parameterSetCount: 2,
            parameterSetPointers: pointers,
            parameterSetSizes: sizes,
            nalUnitHeaderLength: 4,
            formatDescriptionOut: &newDesc
          )
        }
      }
    } else {
      guard let vps = lastVps else { return false }
      descStatus = vps.withUnsafeBytes { vpsRaw -> OSStatus in
        sps.withUnsafeBytes { spsRaw -> OSStatus in
          pps.withUnsafeBytes { ppsRaw -> OSStatus in
            guard let vpsPtr = vpsRaw.baseAddress?.assumingMemoryBound(to: UInt8.self),
                  let spsPtr = spsRaw.baseAddress?.assumingMemoryBound(to: UInt8.self),
                  let ppsPtr = ppsRaw.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
              return -1
            }
            let pointers: [UnsafePointer<UInt8>] = [vpsPtr, spsPtr, ppsPtr]
            let sizes: [Int] = [vps.count, sps.count, pps.count]
            return CMVideoFormatDescriptionCreateFromHEVCParameterSets(
              allocator: kCFAllocatorDefault,
              parameterSetCount: 3,
              parameterSetPointers: pointers,
              parameterSetSizes: sizes,
              nalUnitHeaderLength: 4,
              extensions: nil,
              formatDescriptionOut: &newDesc
            )
          }
        }
      }
    }

    guard descStatus == noErr, let validDesc = newDesc else {
      return false
    }

    let pixelAttrs: [CFString: Any] = [
      kCVPixelBufferPixelFormatTypeKey: Int(kCVPixelFormatType_32BGRA)
    ]
    var newSession: VTDecompressionSession?
    let sessStatus = VTDecompressionSessionCreate(
      allocator: kCFAllocatorDefault,
      formatDescription: validDesc,
      decoderSpecification: nil,
      imageBufferAttributes: pixelAttrs as CFDictionary,
      outputCallback: nil,
      decompressionSessionOut: &newSession
    )
    guard sessStatus == noErr, let validSession = newSession else {
      return false
    }

    formatDesc = validDesc
    session = validSession
    configuredHevc = isHevc
    return true
  }

  private func splitAnnexBNals(_ data: Data) -> [Data] {
    var nals: [Data] = []
    let count = data.count
    var i = 0
    var nalStart = -1

    data.withUnsafeBytes { raw in
      guard let bytes = raw.bindMemory(to: UInt8.self).baseAddress else { return }
      while i < count {
        let is4 = i + 3 < count &&
          bytes[i] == 0 && bytes[i + 1] == 0 && bytes[i + 2] == 0 && bytes[i + 3] == 1
        let is3 = !is4 && i + 2 < count &&
          bytes[i] == 0 && bytes[i + 1] == 0 && bytes[i + 2] == 1

        if is4 || is3 {
          if nalStart >= 0 && nalStart < i {
            nals.append(data.subdata(in: nalStart..<i))
          }
          let scLen = is4 ? 4 : 3
          nalStart = i + scLen
          i += scLen
        } else {
          i += 1
        }
      }
      if nalStart >= 0 && nalStart < count {
        nals.append(data.subdata(in: nalStart..<count))
      }
    }
    return nals
  }
}
