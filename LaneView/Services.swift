import SwiftUI
import AVFoundation
import CoreLocation

final class SpeedService: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published private(set) var kmh: Double? = nil
    @Published private(set) var fixDate: Date?
    @Published private(set) var detail = "Chưa bật GPS"
    @Published private(set) var needsSettings = false
    @Published private(set) var running = false
    private let manager = CLLocationManager()
    private var timer: Timer?
    private var speedFilter = GPSSpeedFilter()
    private var stationaryAnchor: CLLocation?
    var onUpdate: (() -> Void)?

    override init() {
        super.init(); manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        manager.activityType = .automotiveNavigation
        manager.distanceFilter = kCLDistanceFilterNone
        manager.pausesLocationUpdatesAutomatically = true
    }

    var currentSpeed: Int? {
        guard let kmh = kmh, HUDPolicy.fresh(fixDate, now: Date(), limit: HUDPolicy.speedLifetime) else { return nil }
        return Int(kmh.rounded())
    }

    var currentFixDate: Date? {
        currentSpeed == nil ? nil : fixDate
    }

    func setBackground(_ enabled: Bool) {
        manager.allowsBackgroundLocationUpdates = enabled
        manager.showsBackgroundLocationIndicator = enabled
        // Keep an explicitly started HUD + Live Activity session alive even while stopped at traffic lights.
        manager.pausesLocationUpdatesAutomatically = !enabled
    }

    func start(background: Bool = false) {
        running = true
        setBackground(background)
        if manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
        if timer == nil {
            timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                guard let self = self else { return }
                if self.kmh != nil && self.currentSpeed == nil {
                    self.invalidate("Đang chờ GPS")
                }
            }
        }
        updateAuthorization()
    }

    func stop() {
        running = false
        timer?.invalidate(); timer = nil
        manager.stopUpdatingLocation(); setBackground(false)
        needsSettings = false
        invalidate("GPS đã tắt")
    }

    private func invalidate(_ message: String) {
        let changed = kmh != nil || fixDate != nil || detail != message
        speedFilter.reset()
        stationaryAnchor = nil
        kmh = nil; fixDate = nil; detail = message
        if changed { onUpdate?() }
    }

    private func updateAuthorization() {
        guard timer != nil else { return }
        switch manager.authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse:
            if manager.accuracyAuthorization == .reducedAccuracy {
                manager.stopUpdatingLocation()
                needsSettings = true
                invalidate("Bật vị trí chính xác")
            } else {
                needsSettings = false
                if kmh == nil { detail = "Đang chờ GPS" }
                manager.startUpdatingLocation()
            }
        case .denied, .restricted:
            manager.stopUpdatingLocation()
            needsSettings = true
            invalidate("Chưa cấp quyền vị trí")
        default:
            needsSettings = false
            detail = "Chờ quyền vị trí"
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) { updateAuthorization() }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard timer != nil else { return }
        guard manager.accuracyAuthorization == .fullAccuracy else {
            manager.stopUpdatingLocation()
            needsSettings = true
            invalidate("Bật vị trí chính xác")
            return
        }
        guard let l = locations.last,
              HUDPolicy.speedKmh(l.speed, accuracy: l.speedAccuracy, horizontal: l.horizontalAccuracy,
                                 captured: l.timestamp, now: Date()) != nil else {
            invalidate("Tín hiệu GPS yếu"); return
        }
        if speedFilter.isStationary && stationaryAnchor == nil {
            stationaryAnchor = l
        }
        let distFromAnchor = stationaryAnchor.map { l.distance(from: $0) }
        let filteredKmh = speedFilter.update(
            speedMs: l.speed,
            speedAccuracy: l.speedAccuracy,
            horizontalAccuracy: l.horizontalAccuracy,
            courseAccuracy: l.courseAccuracy,
            distanceFromAnchor: distFromAnchor
        )
        if speedFilter.isStationary {
            if stationaryAnchor == nil { stationaryAnchor = l }
        } else {
            stationaryAnchor = nil
        }
        needsSettings = false
        fixDate = l.timestamp; kmh = filteredKmh; detail = "Tốc độ GPS"
        onUpdate?()
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        guard timer != nil else { return }
        invalidate("GPS chưa khả dụng")
    }

    func locationManagerDidPauseLocationUpdates(_ manager: CLLocationManager) {
        guard timer != nil else { return }
        invalidate("GPS đang tạm dừng")
    }
}


final class CameraService:NSObject,ObservableObject,AVCaptureVideoDataOutputSampleBufferDelegate {
    private let sessionLock=NSLock()
    private var _session:AVCaptureSession?
    var session:AVCaptureSession { ensureSession() }
    @Published private(set) var status="Camera đang tắt"
    @Published private(set) var frame:RoadFrame?
    @Published private(set) var running=false
    @Published private(set) var opening=false
    @Published private(set) var aiFailed=false
    @Published private(set) var aiStatus="Chờ camera"
    @Published private(set) var lensFOVDegrees:Double?=nil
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

    private func ensureSession() -> AVCaptureSession {
        sessionLock.lock(); defer { sessionLock.unlock() }
        if let existing = _session { return existing }
        let s = AVCaptureSession()
        _session = s
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName:AVCaptureSession.runtimeErrorNotification,object:s,queue:.main){[weak self] _ in self?.stop(message:"Lỗi camera · mở lại để thử")})
        observers.append(center.addObserver(forName:AVCaptureSession.wasInterruptedNotification,object:s,queue:.main){[weak self] _ in self?.stop(message:"Camera bị gián đoạn · mở lại")})
        return s
    }

    private func existingSession() -> AVCaptureSession? {
        sessionLock.lock(); defer { sessionLock.unlock() }
        return _session
    }

    deinit {
        sessionLock.lock()
        let current = observers
        observers.removeAll()
        sessionLock.unlock()
        for o in current { NotificationCenter.default.removeObserver(o) }
    }

    func start(){
        uiEpoch += 1; let epoch=uiEpoch; status="Đang mở camera…";frame=nil;aiFailed=false;opening=true;aiStatus="Đang chờ ảnh thật"
        let activeSession = ensureSession()
        queue.async { self.requested=true; self.requestEpoch=epoch; self.retryAfter = .distantPast; self.lastMillis=0; self.generation += 1; let token=self.generation
            AVCaptureDevice.requestAccess(for:.video){ allowed in self.queue.async {
                guard self.requested,token==self.generation else{return}
                guard allowed else{self.requested=false;self.report("Chưa cấp quyền camera",false,epoch);return}
                if !self.configured {
                    guard let d=AVCaptureDevice.default(.builtInWideAngleCamera,for:.video,position:.back),let i=try? AVCaptureDeviceInput(device:d) else{self.requested=false;self.report("Không có camera sau",false,epoch);return}
                    activeSession.beginConfiguration();activeSession.sessionPreset = .hd1280x720
                    self.output.videoSettings=[kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_32BGRA]
                    self.output.alwaysDiscardsLateVideoFrames=true
                    guard activeSession.canAddInput(i),activeSession.canAddOutput(self.output) else{activeSession.commitConfiguration();self.requested=false;self.report("Không cấu hình được camera",false,epoch);return}
                    activeSession.addInput(i);activeSession.addOutput(self.output);
                    if d.activeFormat.videoSupportedFrameRateRanges.contains(where:{$0.minFrameRate<=24 && $0.maxFrameRate>=24}), (try? d.lockForConfiguration()) != nil {
                        d.activeVideoMinFrameDuration=CMTime(value:1,timescale:24);d.activeVideoMaxFrameDuration=CMTime(value:1,timescale:24);d.unlockForConfiguration()
                    };self.output.setSampleBufferDelegate(self,queue:self.queue);activeSession.commitConfiguration();self.configured=true;let fov=Double(d.activeFormat.videoFieldOfView);if fov.isFinite,(30...140).contains(fov){DispatchQueue.main.async{self.lensFOVDegrees=fov}}
                }
                self.applyAngle(); if !activeSession.isRunning {activeSession.startRunning()};if !activeSession.isRunning {self.requested=false};self.report(activeSession.isRunning ? "Camera iPhone" : "Không mở được camera",activeSession.isRunning,epoch)
            }}
        }
    }
    func stop(message:String="Camera đang tắt") {
        uiEpoch += 1;frame=nil;opening=false;running=false;aiFailed=false;status=message;aiStatus="Chờ camera"
        let activeSession = existingSession()
        queue.async{
            self.requested=false;self.generation+=1
            if let s = activeSession, s.isRunning { s.stopRunning() }
            self.inferenceQueue.async{self.engine=nil}
        }
    }
    func rotate(_ value:CGFloat){
        let activeSession = existingSession()
        queue.async{guard self.angle != value else{return};self.angle=value;if activeSession?.isRunning == true {self.generation+=1};self.applyAngle();DispatchQueue.main.async{self.frame=nil}}
    }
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
