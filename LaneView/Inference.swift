import Foundation
import CoreImage
import CoreVideo
import AVFoundation
struct RoadFrame {
    let boxes:[Detection]; let lanes:LanePair?; let millis:Double; let captured:Date; let aspect:Double
}
final class RoadEngine {
    private let env:ORTEnv
    private let session:ORTSession
    private let context=CIContext(options:[.cacheIntermediates:false])
    init() throws {
        guard let url=Bundle.main.url(forResource:"yolop",withExtension:"onnx") else {throw NSError(domain:"LaneView.Model",code:1)}
        env=try ORTEnv(loggingLevel:.warning)
        let options=try ORTSessionOptions()
        try options.setIntraOpNumThreads(3)
        session=try ORTSession(env:env,modelPath:url.path,sessionOptions:options)
    }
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
        let data=tensor.withUnsafeBytes {NSMutableData(bytes:$0.baseAddress,length:$0.count)}
        let input=try ORTValue(tensorData:data,elementType:.float,shape:[1,3,320,320])
        let output=try session.run(withInputs:["images":input],outputNames:Set(["det_out","lane_line_seg"]),runOptions:nil)
        func array(_ name:String) throws ->[Float] {
            guard let v=output[name] else {throw NSError(domain:"LaneView.Output",code:1)}
            let d=try v.tensorData() as Data
            guard d.count%4==0 else {throw NSError(domain:"LaneView.Output",code:2)}
            return d.withUnsafeBytes { p in (0..<(p.count/4)).map {p.loadUnaligned(fromByteOffset:$0*4,as:Float.self)} }
        }
        let rawBoxes=try array("det_out"),rawLanes=try array("lane_line_seg")
        guard rawBoxes.count%6==0,rawLanes.count==2*n else {throw NSError(domain:"LaneView.OutputShape",code:1)}
        return RoadFrame(boxes:RoadGeometry.boxes(rawBoxes,box:box),lanes:RoadGeometry.lanes(rawLanes,box:box),millis:(CFAbsoluteTimeGetCurrent()-begin)*1000,captured:captured,aspect:Double(width)/Double(height))
    }
}
