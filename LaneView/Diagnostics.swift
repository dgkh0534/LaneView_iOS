import SwiftUI
import UIKit
import CryptoKit

// Local opt-in session log. No images, audio, credentials or coordinates.
final class TripLog:ObservableObject {
    @Published private(set) var recording=false
    @Published private(set) var latest:URL?
    @Published private(set) var message="Chưa ghi nhật ký"
    private let queue=DispatchQueue(label:"vn.laneview.diagnostics",qos:.utility)
    private var handle:FileHandle?,bytes=0,failed=false
    private var activeURL:URL?
    private var lastFrame=Date.distantPast
    private static let cap=2_000_000
    private static var directory:URL {FileManager.default.urls(for:.documentDirectory,in:.userDomainMask)[0].appendingPathComponent("LaneViewLogs",isDirectory:true)}
    init(){latest=(try? FileManager.default.contentsOfDirectory(at:Self.directory,includingPropertiesForKeys:nil))?.filter{$0.pathExtension=="jsonl"}.sorted{$0.lastPathComponent>$1.lastPathComponent}.first}
    func start(){
        guard !recording else{return}
        let dir=Self.directory, fm=FileManager.default
        do {
            try fm.createDirectory(at:dir,withIntermediateDirectories:true)
            let old=(try fm.contentsOfDirectory(at:dir,includingPropertiesForKeys:nil)).filter{$0.pathExtension=="jsonl"}.sorted{$0.lastPathComponent>$1.lastPathComponent}
            for f in old.dropFirst(4){try? fm.removeItem(at:f)}
            let stamp=ISO8601DateFormatter().string(from:Date()).replacingOccurrences(of:":",with:"-")
            let url=dir.appendingPathComponent("LaneView-"+stamp+"-"+String(UUID().uuidString.prefix(6))+".jsonl")
            guard fm.createFile(atPath:url.path,contents:nil) else{throw CocoaError(.fileWriteUnknown)}
            let h=try FileHandle(forWritingTo:url)
            activeURL=url;recording=true;message="Đang ghi nhật ký";lastFrame = .distantPast
            queue.async{self.handle=h;self.bytes=0;self.failed=false}
            event("session_start",["version":Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "5.1.3","os":UIDevice.current.systemVersion])
        }catch{message="Không tạo được nhật ký"}
    }
    func stop(){
        guard recording else{return};event("session_end",[:]);recording=false;message="Đã lưu nhật ký";let url=activeURL;activeURL=nil
        queue.async {try? self.handle?.close();self.handle=nil;DispatchQueue.main.async{if let url=url{self.latest=url}}}
    }
    func event(_ type:String,_ values:[String:Any]) {
        guard recording else{return}
        var row=values;row["event"]=type;row["utc"]=ISO8601DateFormatter().string(from:Date())
        guard JSONSerialization.isValidJSONObject(row),var data=try? JSONSerialization.data(withJSONObject:row,options:[.sortedKeys]) else{return}
        data.append(10);let payload=data
        queue.async {
            guard !self.failed,let h=self.handle else{return}
            if self.bytes+payload.count>Self.cap {self.failed=true;DispatchQueue.main.async{self.stop();self.message="Đã đạt giới hạn nhật ký 2 MB"};return}
            do {try h.write(contentsOf:payload);self.bytes+=payload.count}
            catch {self.failed=true;DispatchQueue.main.async{self.stop();self.message="Lỗi ghi nhật ký"}}
        }
    }
    func observation(_ f:RoadFrame,source:String,speed:Double?,range:Double?){
        guard recording,Date().timeIntervalSince(lastFrame)>=0.8 else{return};lastFrame=Date()
        var values:[String:Any]=["source":source,"backend":f.backend,"thermal":ProcessInfo.processInfo.thermalState.rawValue,"inference_ms":f.millis.rounded(),"age_ms":(Date().timeIntervalSince(f.captured)*1000).rounded(),"aspect":f.aspect,"orientation":f.orientation,"lane_pair":f.lanes != nil,"partial_lanes":f.partialLanes.count,"vehicles":f.boxes.count,"boxes":f.boxes.map{[$0.x1,$0.y1,$0.x2,$0.y2,$0.score]},"lanes":f.lanes.map{[$0.left.map{[$0.x,$0.y]},$0.right.map{[$0.x,$0.y]}]} ?? f.partialLanes.map{$0.map{[$0.x,$0.y]}}]
        if let speed=speed {values["speed_kmh"]=speed};if let range=range {values["estimated_m"]=range}
        event("observation",values)
    }
}
func cameraProfileKey(source:String,url:String)->String {
    let identity=source=="phone" ? "phone":source+":"+url
    return SHA256.hash(data:Data(identity.utf8)).map{String(format:"%02x",$0)}.joined()
}
