import CoreImage
import CoreMedia
import CoreVideo
import Flutter
import UIKit
import VideoToolbox
import Vision

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private let decoderQueue = DispatchQueue(label: "com.skyfly.l900.video_decoder")
  private let visionQueue = DispatchQueue(label: "com.skyfly.l900.body_tracker")
  private let videoDecoder = IosAnnexBDecoder()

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
          let boxes = Self.detectHumanBodies(in: imgData)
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
  }

  private static func detectHumanBodies(in jpegData: Data) -> [[String: Double]] {
    guard let image = UIImage(data: jpegData),
          let cgImage = image.cgImage else {
      return []
    }
    let rectRequest = VNDetectHumanRectanglesRequest()
    if #available(iOS 15.0, *) {
      rectRequest.upperBodyOnly = false
    }
    let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
    var out: [[String: Double]] = []
    do {
      try handler.perform([rectRequest])
      if let obs = rectRequest.results {
        for item in obs {
          let bb = item.boundingBox
          let topY = max(0.0, min(0.96, 1.0 - (bb.origin.y + bb.size.height)))
          let leftX = max(0.0, min(0.96, bb.origin.x))
          let w = max(0.04, min(1.0 - leftX, bb.size.width))
          let h = max(0.06, min(1.0 - topY, bb.size.height))
          out.append([
            "x": leftX,
            "y": topY,
            "w": w,
            "h": h,
            "confidence": Double(item.confidence),
          ])
        }
      }
      if out.isEmpty, #available(iOS 14.0, *) {
        let poseRequest = VNDetectHumanBodyPoseRequest()
        try handler.perform([poseRequest])
        if let poses = poseRequest.results {
          for pose in poses {
            let pts = try pose.recognizedPoints(.all)
            let valid = pts.values.filter { $0.confidence >= 0.35 }
            guard valid.count >= 4 else { continue }
            var minX = 1.0
            var maxX = 0.0
            var minY = 1.0
            var maxY = 0.0
            var confSum = 0.0
            for pt in valid {
              let x = max(0.0, min(1.0, pt.location.x))
              let yTop = max(0.0, min(1.0, 1.0 - pt.location.y))
              if x < minX { minX = x }
              if x > maxX { maxX = x }
              if yTop < minY { minY = yTop }
              if yTop > maxY { maxY = yTop }
              confSum += Double(pt.confidence)
            }
            let rw = max(0.06, maxX - minX)
            let rh = max(0.10, maxY - minY)
            let leftX = max(0.0, minX - rw * 0.22)
            let topY = max(0.0, minY - rh * 0.16)
            let rightX = min(1.0, maxX + rw * 0.22)
            let botY = min(1.0, maxY + rh * 0.10)
            out.append([
              "x": leftX,
              "y": topY,
              "w": max(0.05, rightX - leftX),
              "h": max(0.08, botY - topY),
              "confidence": confSum / Double(valid.count),
            ])
          }
        }
      }
    } catch {
      return []
    }
    return out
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
