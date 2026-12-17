import Foundation
import CoreImage
import CoreVideo
import AVFoundation

struct RoadFrame {
    let boxes:[Detection]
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

final class RoadEngine {
    private var handle:UnsafeMutableRawPointer
    private let modelPath:String
    private let context=CIContext(options:[.cacheIntermediates:false])
    private var tracker=ADASTracker()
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
        if (lastCapture.map({!LivePolicy.fresh($0,at:captured,limit:1.5)}) ?? true) || (lastAspect.map({abs($0/aspect-1)>0.02}) ?? true) || lastOrientation != orientation {tracker.reset()}
        lastCapture=captured;lastAspect=aspect;lastOrientation=orientation
        var bytes=[UInt8](repeating:114,count:n*4)
        let ok=bytes.withUnsafeMutableBytes { ptr -> Bool in
            guard let ctx=CGContext(data:ptr.baseAddress,width:size,height:size,bitsPerComponent:8,bytesPerRow:size*4,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else{return false}
            ctx.interpolationQuality = .medium
            ctx.draw(cg,in:CGRect(x:box.x,y:size-box.y-box.h,width:box.w,height:box.h));return true
        }
        guard ok else {throw NSError(domain:"LaneView.Frame",code:2)}
        let mean:[Float]=[0.485,0.456,0.406],std:[Float]=[0.229,0.224,0.225]
        var tensor=[Float](repeating:0,count:3*n)
        for c in 0..<3 {for i in 0..<n {tensor[c*n+i]=(Float(bytes[i*4+c])/255-mean[c])/std[c]}}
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
        let rawDetections=RoadGeometry.boxes(rawBoxes,box:box)
        let rawLanePair=RoadGeometry.lanes(rawLanes,box:box)
        let stabilized=tracker.process(boxes:rawDetections,lanes:rawLanePair,at:captured)
        return RoadFrame(
            boxes:stabilized.boxes,
            lanes:stabilized.lanes,
            partialLanes:stabilized.lanes == nil ? RoadGeometry.partialTraces(rawLanes,box:box) : [],
            leadCoasted:stabilized.leadCoasted,
            laneCoasted:stabilized.laneCoasted,
            millis:(CFAbsoluteTimeGetCurrent()-begin)*1000,
            captured:captured,
            aspect:aspect,
            orientation:orientation,
            image:cg,
            backend:LVORTCoreML(handle) != 0 ? "Core ML EP · ANE chưa xác minh" : "CPU"
        )
    }
}
