import Foundation
import CoreImage
import CoreVideo
import AVFoundation
struct RoadFrame {
    let boxes:[Detection]; let lanes:LanePair?; let partialLanes:[[Point]]; let millis:Double; let captured:Date; let aspect:Double
}
final class RoadEngine {
    private let handle:UnsafeMutableRawPointer
    private let context=CIContext(options:[.cacheIntermediates:false])
    init() throws {
        guard let url=Bundle.main.url(forResource:"yolop",withExtension:"onnx") else {throw NSError(domain:"LaneView.Model",code:1)}
        var error=[CChar](repeating:0,count:1024)
        let capacity=error.count
        guard let h=url.path.withCString({ LVORTCreate($0,&error,capacity) }) else {
            throw NSError(domain:"LaneView.Model",code:2,userInfo:[NSLocalizedDescriptionKey:String(cString:error)])
        }
        handle=h
    }
    deinit { LVORTDestroy(handle) }
    func analyze(_ buffer:CVPixelBuffer, captured:Date) throws -> RoadFrame {
        let begin=CFAbsoluteTimeGetCurrent(), size=320, n=320*320
        let width=CVPixelBufferGetWidth(buffer), height=CVPixelBufferGetHeight(buffer)
        let box=Letterbox(width:width,height:height)
        let image=CIImage(cvPixelBuffer:buffer)
        guard let cg=context.createCGImage(image,from:image.extent) else {throw NSError(domain:"LaneView.Frame",code:1)}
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
        let success=tensor.withUnsafeMutableBufferPointer { ptr in
            LVORTRun(handle,ptr.baseAddress,ptr.count,&det,&detCount,&lane,&laneCount,&error,capacity)
        }
        defer { LVORTFree(det); LVORTFree(lane) }
        guard success==1, let d=det, let l=lane else {
            throw NSError(domain:"LaneView.Inference",code:1,userInfo:[NSLocalizedDescriptionKey:String(cString:error)])
        }
        let rawBoxes=Array(UnsafeBufferPointer(start:d,count:detCount))
        let rawLanes=Array(UnsafeBufferPointer(start:l,count:laneCount))
        guard rawBoxes.count%6==0,rawLanes.count==2*n else {throw NSError(domain:"LaneView.OutputShape",code:1)}
        let lanes=RoadGeometry.lanes(rawLanes,box:box)
        return RoadFrame(boxes:RoadGeometry.boxes(rawBoxes,box:box),lanes:lanes,partialLanes:lanes == nil ? RoadGeometry.partialTraces(rawLanes,box:box) : [],millis:(CFAbsoluteTimeGetCurrent()-begin)*1000,captured:captured,aspect:Double(width)/Double(height))
    }
}
