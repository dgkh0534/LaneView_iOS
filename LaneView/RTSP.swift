import SwiftUI
import MobileVLCKit
import ImageIO

// VLC and published state are main-queue only. Model and snapshot decoding are serial.
final class RTSPService:ObservableObject {
    private var _player:VLCMediaPlayer?
    var player:VLCMediaPlayer {
        if let existing = _player { return existing }
        let created = VLCMediaPlayer()
        _player = created
        return created
    }
    @Published private(set) var active=false
    @Published private(set) var playing=false
    @Published private(set) var frame:RoadFrame?
    @Published private(set) var aiStatus="Chờ camera"
    @Published private(set) var confirmedURL:URL?
    @Published private(set) var transport=""
    @Published var status="Chưa kết nối"
    var onDiagnostic:((String,[String:Any])->Void)?
    var onExhausted:(()->Void)?
    private var timer:Timer?
    private var started=Date(),lastEvidence:Date?,lastSubmit=Date.distantPast
    private var token=0,pending=false,eco=true,lastMillis=0.0
    private var pendingSince=Date.distantPast
    private var nextRetry=Date.distantPast, resumeAt:Date?
    private let worker=DispatchQueue(label:"vn.laneview.rtsp.inference",qos:.utility)
    private var engine:RoadEngine? // worker only
    private var lastData:Data? // worker only
    private var folder:URL?
    private var candidates=[CameraCandidate](),index=0,recoveries=0
    private var current:CameraCandidate?,lastGood:CameraCandidate?
    private var viewOnly=false,autoRecovery=true
    private var decodeProgress=DecodeProgress(),lastStats=Date.distantPast
    func setEco(_ value:Bool){eco=value}
    func start(_ plan:[CameraCandidate],viewOnly:Bool=false,autoRecovery:Bool=true){
        stop();guard !plan.isEmpty else{status="URL RTSP không hợp lệ";return}
        candidates=plan;index=0;recoveries=0;lastGood=nil;self.viewOnly=viewOnly;self.autoRecovery=autoRecovery
        active=true;begin(plan[0]);guard active else{return};timer=Timer.scheduledTimer(withTimeInterval:0.25,repeats:true){[weak self] _ in self?.tick()}
    }
    private func clearAttempt(){
        token+=1
        if let p = _player { p.stop(); p.media = nil }
        playing=false;frame=nil;confirmedURL=nil
        let old=folder;folder=nil
        worker.async{self.engine=nil;self.lastData=nil;if let old=old{try? FileManager.default.removeItem(at:old)}}
    }
    private func begin(_ candidate:CameraCandidate){
        clearAttempt();current=candidate;started=Date();lastEvidence=nil;lastSubmit = .distantPast;nextRetry = .distantPast;lastMillis=0;resumeAt=nil;decodeProgress=DecodeProgress();lastStats = .distantPast
        let dir=FileManager.default.temporaryDirectory.appendingPathComponent("lv-snap-"+UUID().uuidString,isDirectory:true)
        do {try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true);folder=dir} catch {stop();status="Không tạo được vùng nhớ ảnh";return}
        let isHTTP = candidate.url.scheme?.lowercased() == "http"
        transport=isHTTP ? "HTTP" : candidate.transport
        status=lastGood==nil ? "Đang kết nối camera (\(index+1)/\(candidates.count))" : "Đang tự kết nối lại (\(recoveries)/\(SmartConnectPolicy.maximumRecoveries))"
        aiStatus="Chờ ảnh camera"
        onDiagnostic?("rtsp_attempt",["candidate":index+1,"total":candidates.count,"transport":transport,"buffer_ms":candidate.cache,"recovery":recoveries,"view_only":viewOnly])
        let media=VLCMedia(url:candidate.url)
        var options:[String:Any]=["network-caching":candidate.cache,"no-audio":NSNull(),"clock-jitter":0,"clock-synchro":0]
        if !isHTTP {
            options[candidate.tcp ? "rtsp-tcp" : "no-rtsp-tcp"]=NSNull()
        }
        media.addOptions(options)
        let p = player
        p.media=media;p.play()
    }
    private func confirm(_ now:Date){
        lastEvidence=now;guard let c=current else{return}
        if confirmedURL==nil {
            confirmedURL=c.url;lastGood=c
            let scheme = c.url.scheme?.lowercased() ?? ""
            if !viewOnly && ((scheme == "rtsp" && SmartConnectPolicy.canPersist(c.url)) || (scheme == "http" && c.url.user == nil && c.url.password == nil)) {
                UserDefaults.standard.set(c.url.absoluteString,forKey:"laneview.lastRTSP")
            }
            onDiagnostic?("rtsp_confirmed",["transport":transport,"buffer_ms":c.cache,"view_only":viewOnly])
        }
        if !playing{playing=true};if status != "Camera JASSO"{status="Camera JASSO"}
    }
    private func failAttempt(_ reason:String){
        onDiagnostic?("rtsp_failure",["reason":reason,"candidate":index+1,"transport":transport])
        var next:CameraCandidate?;var delay=1.0
        if let good=lastGood {
            if autoRecovery {recoveries+=1;next=SmartConnectPolicy.recovery(good,attempt:recoveries);delay=SmartConnectPolicy.backoff(recoveries)}
        } else if index+1<candidates.count {index+=1;next=candidates[index]}
        guard let next=next else{
            let notify=onExhausted
            stop();status="Không nhận được camera · kiểm tra Wi-Fi, quyền mạng và URL";aiStatus="Chưa có ảnh camera"
            notify?()
            return
        }
        clearAttempt();current=next;resumeAt=Date().addingTimeInterval(delay);status="Đang tự thử lại…";aiStatus="Chờ ảnh camera"
    }
    private func tick(){
        guard active else{return}
        let now=Date(),info=ProcessInfo.processInfo
        if info.thermalState == .critical {stop();status="Đã dừng do nhiệt độ";return}
        if let when=resumeAt {if now>=when,let c=current{begin(c)};return}
        guard let p = _player else { return }
        let isPlaying=p.isPlaying
        if !isPlaying {
            if playing{playing=false;confirmedURL=nil;frame=nil;token+=1;worker.async{self.engine=nil;self.lastData=nil}}
            if SmartConnectPolicy.timedOut(lastEvidence:lastEvidence,start:started,now:now){failAttempt("no_playback")};return
        }
        if now.timeIntervalSince(lastStats)>=1 {
            lastStats=now;decodeProgress.observe(LVDecodedFrames(p),now:now)
            if decodeProgress.stalled(at:now){failAttempt("decoder_stalled");return}
        }
        if viewOnly {confirm(now);if aiStatus != "Chỉ xem video" {aiStatus="Chỉ xem video"};return}
        // Show preview when VLC is playing, but only confirm/save after decoding an actual image.
        if !playing {playing=true};if confirmedURL==nil && status != "Đang kiểm tra ảnh…"{status="Đang kiểm tra ảnh…"}
        if pending && now.timeIntervalSince(pendingSince)>20 {
            onDiagnostic?("rtsp_worker_timeout",[:]);stop();status="AI phản hồi quá chậm · thử Chỉ xem video";return
        }
        // Do not time out an ordinary in-flight inference job; its completed snapshot will be reported separately.
        if !pending && SmartConnectPolicy.timedOut(lastEvidence:lastEvidence,start:started,now:now){failAttempt("no_decoded_snapshot");return}
        guard let interval=PowerBudget.interval(eco:eco || info.isLowPowerModeEnabled,thermal:info.thermalState.rawValue,millis:lastMillis,network:true) else{frame=nil;return}
        guard !pending,now>=nextRetry,now.timeIntervalSince(lastSubmit)>=interval,let folder=folder else{return}
        let path=folder.appendingPathComponent(UUID().uuidString+".png"),epoch=token
        pending=true;pendingSince=now;lastSubmit=now
        LVSnapshot(p,path.path)
        worker.async {
            defer {try? FileManager.default.removeItem(at:path)}
            var result:RoadFrame?,message="Không lấy được ảnh RTSP",retry=1.0,decoded=false,duplicate=false
            autoreleasepool {
                let deadline=Date().addingTimeInterval(1.0)
                while Date()<deadline {
                    if let data=try? Data(contentsOf:path),data.count>0,data.count<8_000_000,
                       let src=CGImageSourceCreateWithData(data as CFData,nil),CGImageSourceGetStatus(src) == .statusComplete,
                       let cg=CGImageSourceCreateImageAtIndex(src,0,nil) {
                        decoded=true
                        if data==self.lastData {duplicate=true;message="Ảnh chưa thay đổi";retry=0.5;break}
                        do {if self.engine==nil {self.engine=try RoadEngine()};result=try self.engine!.analyze(cg,captured:now);self.lastData=data;message="Đã nhận ảnh RTSP";retry=0}
                        catch {self.engine=nil;self.lastData=nil;message="AI RTSP chưa khả dụng (\((error as NSError).code))";retry=3}
                        break
                    }
                    Thread.sleep(forTimeInterval:0.05)
                }
            }
            DispatchQueue.main.async {
                self.pending=false
                guard self.token==epoch,self.active,self._player?.isPlaying == true else{return}
                self.nextRetry=Date().addingTimeInterval(retry)
                if decoded {self.confirm(Date())}
                if let f=result {self.lastMillis=f.millis;self.frame=f}
                else if !duplicate {self.frame=nil}
                if self.aiStatus != message {self.aiStatus=message}
                if !decoded {self.onDiagnostic?("rtsp_snapshot_failed",[:])}
                // Identical bytes cannot establish freshness; previous ADAS expires normally.
            }
        }
    }
    func stop(){
        timer?.invalidate();timer=nil;resumeAt=nil;clearAttempt();active=false;current=nil;lastGood=nil;candidates=[];transport="";status="RTSP đã dừng";aiStatus="Chờ camera"
    }
}
struct RTSPPreview:UIViewRepresentable {
    let service:RTSPService
    func makeUIView(context:Context)->UIView{let v=UIView();v.backgroundColor = .black;service.player.drawable=v;return v}
    func updateUIView(_ uiView:UIView,context:Context){}
}
