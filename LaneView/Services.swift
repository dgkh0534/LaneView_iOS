import SwiftUI
import AVFoundation
import CoreLocation

final class SpeedService: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published private(set) var kmh: Double? = nil
    @Published private(set) var detail = "Chưa bật GPS"
    private let manager = CLLocationManager()
    private var lastFix: Date?
    private var timer: Timer?
    override init() {
        super.init(); manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.activityType = .automotiveNavigation
        manager.distanceFilter = kCLDistanceFilterNone
        manager.pausesLocationUpdatesAutomatically = true
    }
    func start() {
        manager.requestWhenInUseAuthorization()
        timer?.invalidate(); timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            if self.lastFix.map({ !LivePolicy.fresh($0,at:Date(),limit:2) }) ?? true { if self.kmh != nil {self.kmh = nil}; if self.manager.authorizationStatus == .authorizedWhenInUse || self.manager.authorizationStatus == .authorizedAlways { if self.detail != "Đang chờ GPS" {self.detail = "Đang chờ GPS"} } }
        }; updateAuthorization()
    }
    func stop() { timer?.invalidate(); timer = nil; manager.stopUpdatingLocation(); lastFix = nil; kmh = nil; detail = "GPS đã tắt" }
    private func updateAuthorization() {
        guard timer != nil else{return}
        switch manager.authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse: if timer != nil { manager.startUpdatingLocation() }
        case .denied, .restricted: kmh = nil; detail = "Chưa cấp quyền vị trí"
        default: detail = "Chờ quyền vị trí"
        }
    }
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) { updateAuthorization() }
    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard timer != nil else{return}; guard let l = locations.last, abs(l.timestamp.timeIntervalSinceNow) <= 2, l.speed >= 0, l.speedAccuracy >= 0, l.speedAccuracy <= 1.5, l.horizontalAccuracy >= 0, l.horizontalAccuracy <= 25 else { kmh = nil; detail = "Tín hiệu GPS chưa đủ tin cậy"; return }
        lastFix = l.timestamp; kmh = l.speed * 3.6; detail = String(format: "GPS · ±%.1f km/h", l.speedAccuracy*3.6)
    }
    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) { guard timer != nil else{return}; kmh = nil; detail = "GPS chưa khả dụng" }
}


final class CameraService:NSObject,ObservableObject,AVCaptureVideoDataOutputSampleBufferDelegate {
    let session=AVCaptureSession()
    @Published private(set) var status="Camera đang tắt"
    @Published private(set) var frame:RoadFrame?
    @Published private(set) var running=false
    @Published private(set) var opening=false
    @Published private(set) var aiFailed=false
    @Published private(set) var aiStatus="Chờ camera"
    private let queue=DispatchQueue(label:"vn.laneview.capture")
    private let inferenceQueue=DispatchQueue(label:"vn.laneview.inference",qos:.utility)
    private let output=AVCaptureVideoDataOutput()
    private var configured=false,requested=false,busy=false
    private var generation=0
    private var uiEpoch=0 // main only
    private var requestEpoch=0 // capture queue only
    private var engine:RoadEngine? // only inferenceQueue
    private var angle:CGFloat=90
    private var lastSubmit=Date.distantPast
    private var retryAfter=Date.distantPast
    private var eco=true, lastMillis=0.0
    func setEco(_ value:Bool){queue.async{self.eco=value}}
    private var observers:[NSObjectProtocol]=[]
    override init(){super.init(); let center=NotificationCenter.default
        observers.append(center.addObserver(forName:AVCaptureSession.runtimeErrorNotification,object:session,queue:.main){[weak self] _ in self?.stop(message:"Lỗi camera · mở lại để thử")})
        observers.append(center.addObserver(forName:AVCaptureSession.wasInterruptedNotification,object:session,queue:.main){[weak self] _ in self?.stop(message:"Camera bị gián đoạn · mở lại")})
    }
    deinit {for o in observers {NotificationCenter.default.removeObserver(o)}}
    func start(){
        uiEpoch += 1; let epoch=uiEpoch; status="Đang mở camera…";frame=nil;aiFailed=false;opening=true;aiStatus="Đang chờ ảnh thật"
        queue.async { self.requested=true; self.requestEpoch=epoch; self.retryAfter = .distantPast; self.lastMillis=0; self.generation += 1; let token=self.generation
            AVCaptureDevice.requestAccess(for:.video){ allowed in self.queue.async {
                guard self.requested,token==self.generation else{return}
                guard allowed else{self.requested=false;self.report("Chưa cấp quyền camera",false,epoch);return}
                if !self.configured {
                    guard let d=AVCaptureDevice.default(.builtInWideAngleCamera,for:.video,position:.back),let i=try? AVCaptureDeviceInput(device:d) else{self.requested=false;self.report("Không có camera sau",false,epoch);return}
                    self.session.beginConfiguration();self.session.sessionPreset = .hd1280x720
                    self.output.videoSettings=[kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_32BGRA]
                    self.output.alwaysDiscardsLateVideoFrames=true
                    guard self.session.canAddInput(i),self.session.canAddOutput(self.output) else{self.session.commitConfiguration();self.requested=false;self.report("Không cấu hình được camera",false,epoch);return}
                    self.session.addInput(i);self.session.addOutput(self.output);
                    if d.activeFormat.videoSupportedFrameRateRanges.contains(where:{$0.minFrameRate<=24 && $0.maxFrameRate>=24}), (try? d.lockForConfiguration()) != nil {
                        d.activeVideoMinFrameDuration=CMTime(value:1,timescale:24);d.activeVideoMaxFrameDuration=CMTime(value:1,timescale:24);d.unlockForConfiguration()
                    };self.output.setSampleBufferDelegate(self,queue:self.queue);self.session.commitConfiguration();self.configured=true
                }
                self.applyAngle(); if !self.session.isRunning {self.session.startRunning()};if !self.session.isRunning {self.requested=false};self.report(self.session.isRunning ? "Camera iPhone" : "Không mở được camera",self.session.isRunning,epoch)
            }}
        }
    }
    func stop(message:String="Camera đang tắt") {uiEpoch += 1;frame=nil;opening=false;running=false;aiFailed=false;status=message;aiStatus="Chờ camera";queue.async{self.requested=false;self.generation+=1;if self.session.isRunning{self.session.stopRunning()};self.inferenceQueue.async{self.engine=nil}}}
    func rotate(_ value:CGFloat){queue.async{guard self.angle != value else{return};self.angle=value;if self.session.isRunning {self.generation+=1};self.applyAngle();DispatchQueue.main.async{self.frame=nil}}}
    private func applyAngle(){if let c=output.connection(with:.video),c.isVideoRotationAngleSupported(angle){c.videoRotationAngle=angle}}
    private func report(_ message:String,_ active:Bool,_ token:Int){DispatchQueue.main.async{guard self.uiEpoch==token else{return};self.status=message;self.running=active;self.opening=false}}
    func captureOutput(_ output:AVCaptureOutput,didOutput sampleBuffer:CMSampleBuffer,from connection:AVCaptureConnection){
        let now=Date(),info=ProcessInfo.processInfo
        guard let interval=PowerBudget.interval(eco:eco || info.isLowPowerModeEnabled,thermal:info.thermalState.rawValue,millis:lastMillis,network:false),requested,!busy,now>=retryAfter,now.timeIntervalSince(lastSubmit)>=interval,let buffer=CMSampleBufferGetImageBuffer(sampleBuffer) else{return}
        busy=true;lastSubmit=now;let token=generation;let epoch=requestEpoch;let orientation=Int(angle)
        inferenceQueue.async {
            let result:Result<RoadFrame,Error>=Result{if self.engine==nil{self.engine=try RoadEngine()};return try self.engine!.analyze(buffer,captured:now,orientation:orientation)}
            if case .failure=result {self.engine=nil}
            self.queue.async {self.busy=false;if case .success(let f)=result {self.lastMillis=f.millis};if case .failure=result {self.retryAfter=Date().addingTimeInterval(3)};guard self.requested,token==self.generation else{return}
                DispatchQueue.main.async {guard self.running,self.uiEpoch==epoch else{return};switch result {case .success(let f):self.frame=f;if self.aiFailed{self.aiFailed=false};if self.aiStatus != "Đã phân tích ảnh thật"{self.aiStatus="Đã phân tích ảnh thật"};case .failure(let error):self.frame=nil;if !self.aiFailed{self.aiFailed=true};self.aiStatus="AI chưa khả dụng (\((error as NSError).code))"}}
            }
        }
    }
}
struct CameraPreview:UIViewRepresentable {
    let service:CameraService
    final class Preview:UIView {
        var onRotate:((CGFloat)->Void)?
        override class var layerClass:AnyClass {AVCaptureVideoPreviewLayer.self}
        var videoLayer:AVCaptureVideoPreviewLayer {layer as! AVCaptureVideoPreviewLayer}
        override func layoutSubviews(){super.layoutSubviews();let o=window?.windowScene?.interfaceOrientation ?? .portrait;let a:CGFloat=o == .landscapeLeft ? 0:o == .landscapeRight ? 180:90;if let c=videoLayer.connection,c.isVideoRotationAngleSupported(a){c.videoRotationAngle=a};onRotate?(a)}
    }
    func makeUIView(context:Context)->Preview {let v=Preview();v.videoLayer.session=service.session;v.videoLayer.videoGravity = .resizeAspect;v.onRotate={service.rotate($0)};return v}
    func updateUIView(_ uiView:Preview,context:Context){}
}
