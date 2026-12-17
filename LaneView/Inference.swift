import Foundation
import CoreImage
import CoreVideo
import AVFoundation
import Vision
import Metal

struct RoadFrame {
    let boxes:[Detection]
    let surrounding:[SurroundingVehicle]
    let lanes:LanePair?
    let partialLanes:[[Point]]
    let leadCoasted:Bool
    let laneCoasted:Bool
    let millis:Double
    let captured:Date
    let aspect:Double
    let orientation:Int
    let image:CGImage
    let backend:String
}

// Hardware-accelerated Apple Vision optical tracker used ONLY to refine lead-vehicle
// position during momentary YOLOP CoreML dropouts (glare, shadows, RTSP compression).
// Never runs when YOLOP has a fresh lock (0 ms overhead on steady frames) and never
// overrides calibrated RangeProfile coasted-frame safety.
private final class VisionLeadTracker {
    private static let minConfidence: VNConfidence = 0.55
    private static let maxConsecutiveTracked = 4

    private var sequenceHandler: VNSequenceRequestHandler?
    private var activeObservation: VNDetectedObjectObservation?
    private var seedImage: CGImage?
    private var seedDetection: Detection?
    private var trackedCount = 0

    func reset() {
        sequenceHandler = nil
        activeObservation = nil
        seedImage = nil
        seedDetection = nil
        trackedCount = 0
    }

    func anchor(_ detection: Detection, on image: CGImage) {
        sequenceHandler = nil
        activeObservation = nil
        seedImage = image
        seedDetection = detection
        trackedCount = 0
    }

    func track(on image: CGImage, fallback: Detection, lanes: LanePair?) -> Detection? {
        guard trackedCount < Self.maxConsecutiveTracked else {
            reset()
            return nil
        }

        do {
            let handler: VNSequenceRequestHandler
            var currentObs: VNDetectedObjectObservation

            if let existingHandler = sequenceHandler, let existingObs = activeObservation {
                handler = existingHandler
                currentObs = existingObs
            } else {
                guard let seedImg = seedImage, let seedDet = seedDetection else { return nil }
                let freshHandler = VNSequenceRequestHandler()
                let initialObs = VNDetectedObjectObservation(boundingBox: Self.toVisionRect(seedDet))
                let primeReq = VNTrackObjectRequest(detectedObjectObservation: initialObs)
                primeReq.trackingLevel = .accurate
                try freshHandler.perform([primeReq], on: seedImg)
                guard let primed = primeReq.results?.first as? VNDetectedObjectObservation else {
                    reset()
                    return nil
                }
                handler = freshHandler
                currentObs = primed
                sequenceHandler = freshHandler
                seedImage = nil
                seedDetection = nil
            }

            let trackReq = VNTrackObjectRequest(detectedObjectObservation: currentObs)
            trackReq.trackingLevel = .accurate
            try handler.perform([trackReq], on: image)

            guard let result = trackReq.results?.first as? VNDetectedObjectObservation,
                  result.confidence >= Self.minConfidence else {
                reset()
                return nil
            }

            let tracked = Self.fromVisionRect(result.boundingBox, score: Double(result.confidence))
            guard Self.isPhysicallyPlausible(tracked, fallback: fallback, lanes: lanes) else {
                reset()
                return nil
            }

            activeObservation = result
            trackedCount += 1
            // Blend real Vision pixel track (72%) with Kalman prediction (28%) for smooth stability.
            return tracked.blended(with: fallback, alpha: 0.72)
        } catch {
            reset()
            return nil
        }
    }

    static func toVisionRect(_ d: Detection) -> CGRect {
        let x = max(0.0, min(0.999, d.x1))
        let w = max(0.001, min(1.0 - x, d.x2 - d.x1))
        let h = max(0.001, min(1.0, d.y2 - d.y1))
        let y = max(0.0, min(1.0 - h, 1.0 - d.y2))
        return CGRect(x: x, y: y, width: w, height: h)
    }

    static func fromVisionRect(_ r: CGRect, score: Double) -> Detection {
        let x1 = max(0.0, min(1.0, Double(r.minX)))
        let x2 = max(0.0, min(1.0, Double(r.maxX)))
        let y1 = max(0.0, min(1.0, Double(1.0 - r.maxY)))
        let y2 = max(0.0, min(1.0, Double(1.0 - r.minY)))
        return Detection(x1: x1, y1: y1, x2: x2, y2: y2, score: score)
    }

    private static func isPhysicallyPlausible(_ tracked: Detection, fallback: Detection, lanes: LanePair?) -> Bool {
        let tw = tracked.x2 - tracked.x1
        let th = tracked.y2 - tracked.y1
        let fw = max(0.001, fallback.x2 - fallback.x1)
        let fh = max(0.001, fallback.y2 - fallback.y1)
        guard tw.isFinite, th.isFinite,
              tw >= 0.042, tw <= 0.78,
              th >= 0.042, th <= 0.78,
              tracked.y2 >= 0.40, tracked.y2 <= 0.99 else {
            return false
        }
        let wRatio = tw / fw
        let hRatio = th / fh
        guard (0.58...1.70).contains(wRatio), (0.58...1.70).contains(hRatio) else {
            return false
        }
        guard abs(tracked.center - fallback.center) <= 0.16,
              abs(tracked.y2 - fallback.y2) <= 0.14 else {
            return false
        }
        let corridor = LeadVehicleTracker.corridorBounds(at: tracked.y2, lanes: lanes)
        let width = max(0.08, corridor.right - corridor.left)
        return tracked.center >= corridor.left - width * 0.10 &&
               tracked.center <= corridor.right + width * 0.10
    }
}

final class RoadEngine {
    // Precomputed ImageNet/BDD100K channel LUTs (bit-exact with (v/255 - mean)/std, zero per-pixel division).
    private static let lutR: [Float] = (0..<256).map { (Float($0) / 255.0 - 0.485) / 0.229 }
    private static let lutG: [Float] = (0..<256).map { (Float($0) / 255.0 - 0.456) / 0.224 }
    private static let lutB: [Float] = (0..<256).map { (Float($0) / 255.0 - 0.406) / 0.225 }

    private var handle:UnsafeMutableRawPointer
    private let modelPath:String
    private let context:CIContext
    private var tracker=ADASTracker()
    private let visionTracker=VisionLeadTracker()
    private var lastCapture:Date?
    private var lastAspect:Double?
    private var lastOrientation:Int?

    init() throws {
        guard let url=Bundle.main.url(forResource:"yolop",withExtension:"onnx") else {throw NSError(domain:"LaneView.Model",code:1)}
        var error=[CChar](repeating:0,count:1024)
        let capacity=error.count
        guard let h=url.path.withCString({ LVORTCreate($0,&error,capacity) }) else {
            throw NSError(domain:"LaneView.Model",code:2,userInfo:[NSLocalizedDescriptionKey:String(cString:error)])
        }
        handle=h; modelPath=url.path
        if let metalDevice = MTLCreateSystemDefaultDevice() {
            context = CIContext(mtlDevice: metalDevice, options: [.cacheIntermediates: false])
        } else {
            context = CIContext(options: [.cacheIntermediates: false])
        }
    }

    deinit { LVORTDestroy(handle) }

    func analyze(_ buffer:CVPixelBuffer, captured:Date,orientation:Int=0) throws -> RoadFrame {
        let input=CIImage(cvPixelBuffer:buffer)
        let k=min(1,640/max(input.extent.width,input.extent.height))
        let scaled=input.transformed(by:CGAffineTransform(scaleX:k,y:k))
        guard let cg=context.createCGImage(scaled,from:scaled.extent.integral) else {throw NSError(domain:"LaneView.Frame",code:1)}
        return try analyze(cg,captured:captured,orientation:orientation)
    }

    func analyze(_ cg:CGImage,captured:Date,orientation:Int=0) throws -> RoadFrame {
        let begin=CFAbsoluteTimeGetCurrent(), size=320, n=320*320
        let width=cg.width,height=cg.height,aspect=Double(width)/Double(height)
        let box=Letterbox(width:width,height:height)
        if (lastCapture.map({!LivePolicy.fresh($0,at:captured,limit:2.5)}) ?? true) || (lastAspect.map({abs($0/aspect-1)>0.02}) ?? true) || lastOrientation != orientation {
            tracker.reset()
            visionTracker.reset()
        }
        lastCapture=captured;lastAspect=aspect;lastOrientation=orientation

        var bytes=[UInt8](repeating:114,count:n*4)
        let ok=bytes.withUnsafeMutableBytes { ptr -> Bool in
            guard let ctx=CGContext(data:ptr.baseAddress,width:size,height:size,bitsPerComponent:8,bytesPerRow:size*4,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else{return false}
            ctx.interpolationQuality = .high
            ctx.draw(cg,in:CGRect(x:box.x,y:size-box.y-box.h,width:box.w,height:box.h));return true
        }
        guard ok else {throw NSError(domain:"LaneView.Frame",code:2)}

        var tensor=[Float](repeating:0,count:3*n)
        bytes.withUnsafeBufferPointer { srcBuf in
            tensor.withUnsafeMutableBufferPointer { dstBuf in
                guard let src = srcBuf.baseAddress, let dst = dstBuf.baseAddress else { return }
                let lutR = Self.lutR
                let lutG = Self.lutG
                let lutB = Self.lutB
                let dstG = dst.advanced(by: n)
                let dstB = dst.advanced(by: 2 * n)
                for i in 0..<n {
                    let p = i << 2
                    dst[i]  = lutR[Int(src[p])]
                    dstG[i] = lutG[Int(src[p + 1])]
                    dstB[i] = lutB[Int(src[p + 2])]
                }
            }
        }

        var det:UnsafeMutablePointer<Float>?, lane:UnsafeMutablePointer<Float>?
        var detCount=0, laneCount=0
        var error=[CChar](repeating:0,count:1024)
        let capacity=error.count
        var success=tensor.withUnsafeMutableBufferPointer { ptr in
            LVORTRun(handle,ptr.baseAddress,ptr.count,&det,&detCount,&lane,&laneCount,&error,capacity)
        }
        if success != 1, LVORTCoreML(handle) != 0,
           let cpu=modelPath.withCString({LVORTCreateCPU($0,&error,capacity)}) {
            LVORTDestroy(handle);handle=cpu
            success=tensor.withUnsafeMutableBufferPointer { ptr in
                LVORTRun(handle,ptr.baseAddress,ptr.count,&det,&detCount,&lane,&laneCount,&error,capacity)
            }
        }
        defer { LVORTFree(det); LVORTFree(lane) }
        guard success==1, let d=det, let l=lane else {
            throw NSError(domain:"LaneView.Inference",code:1,userInfo:[NSLocalizedDescriptionKey:String(cString:error)])
        }

        let rawBoxes=Array(UnsafeBufferPointer(start:d,count:detCount))
        let rawLanes=Array(UnsafeBufferPointer(start:l,count:laneCount))
        guard rawBoxes.count%6==0,rawLanes.count==2*n else {throw NSError(domain:"LaneView.OutputShape",code:1)}

        let cleanLanes=Self.denoiseLaneLogits(rawLanes,box:box,size:size)
        let rawDetections=RoadGeometry.boxes(rawBoxes,box:box)
        let rawLanePair=RoadGeometry.lanes(cleanLanes,box:box)
        let stabilized=tracker.process(boxes:rawDetections,lanes:rawLanePair,at:captured)

        var finalBoxes=stabilized.boxes
        var usedVision=false
        if let lead = stabilized.leadVehicle {
            if !stabilized.leadCoasted {
                visionTracker.anchor(lead, on: cg)
            } else if let refined = visionTracker.track(on: cg, fallback: lead, lanes: stabilized.lanes) {
                finalBoxes = [refined]
                usedVision = true
            }
        } else {
            visionTracker.reset()
        }

        let coreMLActive = LVORTCoreML(handle) != 0
        let backendLabel: String
        if coreMLActive {
            backendLabel = usedVision ? "Core ML + Vision" : "Core ML · Metal LUT"
        } else {
            backendLabel = usedVision ? "CPU + Vision" : "CPU · Metal LUT"
        }

        return RoadFrame(
            boxes:finalBoxes,
            surrounding:stabilized.surrounding,
            lanes:stabilized.lanes,
            partialLanes:stabilized.lanes == nil ? RoadGeometry.partialTraces(cleanLanes,box:box) : [],
            leadCoasted:stabilized.leadCoasted,
            laneCoasted:stabilized.laneCoasted,
            millis:(CFAbsoluteTimeGetCurrent()-begin)*1000,
            captured:captured,
            aspect:aspect,
            orientation:orientation,
            image:cg,
            backend:backendLabel
        )
    }

    // Symmetric zero-bias 3-tap horizontal smoothing ([0.2, 0.6, 0.2]) inside the road ROI.
    // Suppresses isolated 1px RTSP/JPEG compression speckles while preserving multi-pixel lane peaks
    // and never fabricating lanes over pure background.
    static func denoiseLaneLogits(_ raw: [Float], box: Letterbox, size: Int = 320) -> [Float] {
        let n = size * size
        guard raw.count == 2 * n,
              box.w >= 4, box.h >= 4,
              box.x >= 0, box.y >= 0,
              box.x + box.w <= size, box.y + box.h <= size else {
            return raw
        }
        var out = raw
        let startY = max(box.y, box.y + Int(Double(box.h) * 0.38))
        let endY = min(size - 1, box.y + box.h - 1)
        let startX = box.x + 1
        let endX = box.x + box.w - 2
        guard startY <= endY, startX <= endX else { return raw }

        raw.withUnsafeBufferPointer { srcBuf in
            out.withUnsafeMutableBufferPointer { dstBuf in
                guard let src = srcBuf.baseAddress, let dst = dstBuf.baseAddress else { return }
                for y in startY...endY {
                    let row = y * size
                    for x in startX...endX {
                        let i = row + x
                        let bgL = src[i - 1], bgC = src[i], bgR = src[i + 1]
                        let fgL = src[n + i - 1], fgC = src[n + i], fgR = src[n + i + 1]
                        guard bgL.isFinite, bgC.isFinite, bgR.isFinite,
                              fgL.isFinite, fgC.isFinite, fgR.isFinite else { continue }
                        dst[i]     = 0.2 * bgL + 0.6 * bgC + 0.2 * bgR
                        dst[n + i] = 0.2 * fgL + 0.6 * fgC + 0.2 * fgR
                    }
                }
            }
        }
        return out
    }
}
