import SwiftUI
import Combine
import UIKit
import AVFoundation

private let mint=Color(red:0.65,green:0.92,blue:0.82)
private let sensingBlue=Color(red:0.42,green:0.82,blue:1.0)
@main struct LaneViewApp:App {var body:some Scene {WindowGroup {Dashboard().preferredColorScheme(.dark)}}}
struct Dashboard:View {
    enum Source:String {case phone, wifi}
    enum ViewMode:Int {case hud = 0, map = 1, adas = 2, camera = 3}
    @StateObject private var gps=SpeedService()
    @StateObject private var camera=CameraService()
    @StateObject private var rtsp=RTSPService()
    @StateObject private var discovery=RTSPDiscovery()
    @StateObject private var log=TripLog()
    @StateObject private var companion=Companion()
    @State private var mode:ViewMode = .hud
    @State private var lastBackend="Chờ AI"
    @State private var signingExpiry:Date?
    @State private var freshnessTick=Date()
    @State private var thermalState=ProcessInfo.processInfo.thermalState
    @AppStorage("laneview.eco") private var eco=true
    @State private var urlText=UserDefaults.standard.string(forKey:"laneview.lastRTSP") ?? ""
    @AppStorage("laneview.experimentalWarning") private var experimentalWarning=false
    @State private var diagnosticImage:URL?
    @State private var profiles:[String:RangeProfile] = (try? JSONDecoder().decode([String:RangeProfile].self,from:UserDefaults.standard.data(forKey:"laneview.rangeProfiles") ?? Data())) ?? [:]
    @State private var thermalAlert=false
    @State private var activeURL=""
    @State private var copiedDiscoveryLog=false
    private var hudOnly:Bool {mode == .hud}
    private var mapOnly:Bool {mode == .map}
    private var adasOnly:Bool {mode == .adas}
    private var showCamera:Bool {mode == .adas || mode == .camera}
    private var appVersion:String {
        let short=Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "5.2.1"
        if let build=Bundle.main.object(forInfoDictionaryKey:"CFBundleVersion") as? String,!build.isEmpty {
            return "\(short) (\(build))"
        }
        return short
    }
    private var profileKey:String {cameraProfileKey(source:source.rawValue,url:source == .wifi ? (rtsp.confirmedURL?.absoluteString ?? "") : activeURL)}
    private var latestFrame:RoadFrame? {source == .phone ? (camera.running ? camera.frame:nil):(rtsp.playing ? rtsp.frame:nil)}
    private func freshFrame(at now:Date)->RoadFrame? {latestFrame.flatMap{LivePolicy.fresh($0.captured,at:now,limit:1.5) ? $0:nil}}
    private var currentFreshFrame:RoadFrame? {freshFrame(at:Date())}
    private func reading(_ f:RoadFrame?,at now:Date=Date())->RangeReading? {
        // Never compute calibrated metric distance from coasted/held targets or lanes.
        guard let f=f,LivePolicy.fresh(f.captured,at:now,limit:1.5),!f.leadCoasted,!f.laneCoasted,source == .phone || rtsp.confirmedURL != nil,let p=profiles[profileKey] else{return nil}
        return p.reading(boxes:f.boxes,lane:f.lanes,aspect:f.aspect,orientation:f.orientation)
    }
    private func estimated(_ f:RoadFrame?)->Double? {reading(f)?.metres}
    private var reference:Double? {guard gps.currentSpeed != nil,let speed=gps.kmh else{return nil};return RoadGeometry.threshold(speed)}
    private func publishCompanion(force: Bool = false){
        guard companion.enabled else{return}
        let speed = gps.currentSpeed
        let note = speed == nil ? gps.detail : nil
        // Camera processing is foreground-only. Never preserve range when Waze is foreground.
        guard UIApplication.shared.applicationState == .active else {
            companion.publish(.gps(speed, captured: gps.currentFixDate, statusNote: note), force: force)
            return
        }
        let now=Date()
        let frame=freshFrame(at:now), r=reading(frame,at:now)
        let ref=reference
        let state=LaneActivity.ContentState(distance:r.map{Int($0.metres.rounded())},margin:r.map{Int(ceil($0.margin))},speed:speed,reference:ref.map{Int($0)},caution:r.map{v in ref.map{v.lower<$0} ?? false} ?? false,source:r==nil ? "GPS" : sourceName,captured:r==nil ? nil:frame?.captured,speedCaptured:gps.currentFixDate,statusNote:note)
        companion.publish(state, force: force)
    }
    private func toggleHUD() {
        if companion.hudActive {
            companion.stop()
            if !mapOnly && !busy { gps.stop() }
            return
        }
        guard canStart() else { return }
        companion.startHUD()
        gps.start(background: companion.enabled)
        publishCompanion(force: true)
    }
    private func saveProfile(_ p:RangeProfile){profiles[profileKey]=p;persistProfiles();log.event("calibration_saved",["source":sourceName,"check_error_m":p.residual,"min_m":p.marks[0].metres,"max_m":p.marks[2].metres])}
    private func persistProfiles(){if let d=try? JSONEncoder().encode(profiles){UserDefaults.standard.set(d,forKey:"laneview.rangeProfiles")}}
    private func recordFrame(){if let f=currentFreshFrame {if lastBackend != f.backend {lastBackend=f.backend;log.event("ai_backend",["backend":f.backend])};log.observation(f,source:sourceName,speed:gps.kmh,range:estimated(f))};publishCompanion()}

    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var source:Source = .phone
    @State private var selected=false
    @State private var settings=false
    @State private var showInfo=false
    @State private var urlError=false
    @AppStorage("laneview.preferTCP") private var preferTCP=true
    @AppStorage("laneview.autoRecovery") private var autoRecovery=true
    @AppStorage("laneview.viewOnly") private var viewOnly=false
    @AppStorage("laneview.rtspCache") private var rtspCache=350
    @AppStorage("laneview.autoLog") private var autoLog=false
    @State private var lastAutomatic=true
    private var active:Bool {source == .phone ? camera.running:rtsp.playing}
    private var status:String {source == .phone ? camera.status:rtsp.status}
    private var connecting:Bool {source == .phone ? camera.opening : rtsp.active && !rtsp.playing}
    private var busy:Bool {source == .phone ? camera.running || camera.opening:rtsp.active}
    private var sourceName:String {source == .phone ? "iPhone" : "JASSO"}
    var body:some View {
        // The footer is a layout sibling, not an overlay: scrolling content
        // must never be drawn underneath the controls or signing reminder.
        VStack(spacing:0) {
            GeometryReader { geo in
                let landscape=geo.size.width>geo.size.height
                let evalTime = active ? freshnessTick : Date()
                let frame=freshFrame(at:evalTime)
                ScrollView { VStack(alignment:.leading,spacing:14){
                    header
                    Picker("Chế độ xem",selection:Binding(get:{mode.rawValue},set:{raw in
                        var transaction=Transaction(animation:nil)
                        transaction.disablesAnimations=true
                        withTransaction(transaction){mode = ViewMode(rawValue:raw) ?? .hud}
                    })) {
                        Text("HUD").tag(ViewMode.hud.rawValue)
                        Text("Bản đồ").tag(ViewMode.map.rawValue)
                        Text("ADAS").tag(ViewMode.adas.rawValue)
                        Text("Camera").tag(ViewMode.camera.rawValue)
                    }.pickerStyle(.segmented)
                    if showCamera && !companion.enabled && companion.message.hasPrefix("Không") {
                        Text(companion.message).font(.caption).foregroundStyle(.orange)
                    }
                    if showCamera {
                        Button(action:toggleHUD) {
                            Label(companion.hudActive ? "Tắt HUD" : "Bật HUD",systemImage:"speedometer")
                                .font(.caption.weight(.semibold))
                        }.buttonStyle(.glass).foregroundStyle(.white)
                    }
                    if hudOnly {
                        let r=reading(frame,at:evalTime)
                        DriverHUD(
                            speed:gps.currentSpeed,
                            speedTimestamp:gps.currentFixDate,
                            distance:r.map{Int($0.metres.rounded())},
                            caution:r.map{v in reference.map{v.lower<$0} ?? false} ?? false,
                            gpsStatus:gps.detail,
                            enabled:companion.hudActive,
                            liveActivityActive:companion.enabled,
                            liveActivityDenied:companion.permissionDenied,
                            locationNeedsSettings:gps.needsSettings,
                            thermalThrottled:thermalState == .serious,
                            cameraActive:active,
                            toggle:toggleHUD
                        )
                    } else if mapOnly {
                        let mapHeight=landscape ? max(200,geo.size.height-150) : max(260,min(420,geo.size.height*0.44))
                        MapHUDView(
                            speed:gps.currentSpeed,
                            speedTimestamp:gps.currentFixDate,
                            gpsStatus:gps.detail,
                            enabled:companion.hudActive,
                            liveActivityActive:companion.enabled,
                            liveActivityDenied:companion.permissionDenied,
                            locationNeedsSettings:gps.needsSettings,
                            thermalThrottled:thermalState == .serious,
                            mapHeight:mapHeight,
                            toggleHUD:toggleHUD
                        )
                    }
                    // Keep the drawable and capture session mounted only once started, even when
                    // visually hidden, so switching between HUD/Map/ADAS/Camera avoids rebuilding sessions.
                    let sideBySide=landscape && mode == .camera
                    let previewHeight=landscape ? max(150,geo.size.height-170) : min(260,min(geo.size.width*0.67,max(120,geo.size.height*0.30)))
                    let layout=sideBySide ? AnyLayout(HStackLayout(alignment:.top,spacing:12)) : AnyLayout(VStackLayout(alignment:.leading,spacing:adasOnly ? 0 : 12))
                    layout {
                        cameraPanel(height:previewHeight,frame:mode == .camera ? frame : nil)
                            .fixedSize(horizontal:false,vertical:true)
                            .opacity(mode == .camera ? 1 : 0)
                            .frame(height:mode == .camera ? nil : 0,alignment:.top)
                            .clipped()
                            .allowsHitTesting(mode == .camera)
                            .accessibilityHidden(mode != .camera)
                        if showCamera { adasPanel(height:adasOnly ? max(180,min(420,geo.size.height*0.54)) : sideBySide ? max(110,geo.size.height-240) : max(105,min(190,geo.size.height*0.20)),frame:frame) }
                    }.frame(height:showCamera ? nil : 0,alignment:.top).clipped()
                }.padding(.horizontal,16).padding(.top,8).padding(.bottom,12)}
                    .scrollIndicators(.hidden)
                    .clipped()
            }.frame(maxWidth:.infinity,maxHeight:.infinity).clipped()
            bottomBar
        }.background { Color(red:0.045,green:0.06,blue:0.075).ignoresSafeArea() }
        .sheet(isPresented:$settings){sourceSheet.presentationDetents([.medium,.large]).presentationDragIndicator(.visible)}
        .sheet(isPresented:$showInfo){infoSheet}
        .alert("iPhone quá nóng",isPresented:$thermalAlert){Button("OK",role:.cancel){}}message:{Text("HUD, camera và AI đã dừng. Để iPhone nguội rồi mở lại khi xe đỗ.")}
        .task(id: active) {
            guard active else { return }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 500_000_000)
                guard !Task.isCancelled else { break }
                freshnessTick = Date()
                publishCompanion()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for:ProcessInfo.thermalStateDidChangeNotification).receive(on:RunLoop.main)){_ in
            let state=ProcessInfo.processInfo.thermalState
            thermalState=state
            log.event("thermal",["state":state.rawValue]);if state == .critical && (busy || companion.hudActive) {stopAll();thermalAlert=true}
        }
        .onAppear {
            companion.clearOrphans(); signingExpiry=SigningExpiry.installed()
            thermalState=ProcessInfo.processInfo.thermalState
            // CoreLocation delegate delivers fixes in background without SwiftUI rendering.
            gps.onUpdate = { [weak gps, weak companion] in
                Task { @MainActor in
                    guard let gps = gps, let companion = companion, companion.enabled,
                          UIApplication.shared.applicationState != .active else { return }
                    let speed = gps.currentSpeed
                    let note = speed == nil ? gps.detail : nil
                    companion.publish(.gps(speed, captured: gps.currentFixDate, statusNote: note))
                }
            }
            companion.onEnded = { [weak gps, weak camera, weak rtsp] in
                guard let gps = gps else { return }
                if camera?.running == true || camera?.opening == true || rtsp?.active == true { gps.setBackground(false) }
                else { gps.stop() }
            }
        }
        .onOpenURL { url in
            if url.scheme == "laneview" && url.host == "hud" { mode = .hud }
        }
        .onChange(of:settings){_,isOpen in
            if !isOpen {
                discovery.cancel()
                copiedDiscoveryLog=false
            }
        }
        .onChange(of:mode){_,newMode in
            if newMode == .map {
                if !gps.running { gps.start(background: companion.enabled) }
            } else if !companion.hudActive && !busy {
                gps.stop()
            }
        }
        .onChange(of:gps.fixDate){_,_ in publishCompanion()}
        .onChange(of:gps.detail){_,_ in publishCompanion()}
        .onChange(of:eco){_,v in camera.setEco(v);rtsp.setEco(v)}
        .onChange(of:camera.frame?.captured){_,_ in recordFrame()}
        .onChange(of:rtsp.frame?.captured){_,_ in recordFrame()}
        .onChange(of:camera.aiStatus){_,v in if source == .phone {log.event("ai_status",["source":"iPhone","state":v])}}
        .onChange(of:rtsp.aiStatus){_,v in if source == .wifi {log.event("ai_status",["source":"JASSO","state":v])}}
        .onChange(of:rtsp.status){_,v in if source == .wifi {log.event("camera_status",["source":"JASSO","state":v])}}
        .onChange(of:camera.status){_,v in if source == .phone {log.event("camera_status",["source":"iPhone","state":v])}}
        .onChange(of:phase){_,p in
            if p == .background {
                discovery.cancel(); stopCamera(); log.stop()
                if companion.enabled {
                    let speed=gps.currentSpeed
                    let note=speed == nil ? gps.detail : nil
                    companion.publish(.gps(speed,captured:gps.currentFixDate,statusNote:note),force:true)
                } else {
                    // Stop foreground-only GPS (HUD without Live Activity or Apple Maps tab) in background to save power and heat.
                    gps.stop()
                }
            } else if p == .active {
                signingExpiry=SigningExpiry.installed()
                thermalState=ProcessInfo.processInfo.thermalState
                if companion.hudActive {
                    let liveOK = companion.retryLiveActivityIfNeeded()
                    if !gps.running { gps.start(background: liveOK) }
                    else { gps.setBackground(liveOK) }
                } else if mapOnly && !gps.running {
                    gps.start(background: false)
                }
                publishCompanion(force:true)
            }
        }
        .onChange(of:camera.opening){_,opening in if !opening && !camera.running && source == .phone {releaseIdle()}}
        .onChange(of:camera.running){_,running in if !running && !camera.opening && source == .phone {releaseIdle()}}
        .onChange(of:rtsp.active){_,active in if !active && source == .wifi && !rtsp.active {releaseIdle()}}
        .onDisappear{discovery.cancel();stopAll();gps.onUpdate=nil;companion.onEnded=nil}
    }
    private var bottomBar:some View {
        VStack(spacing:8) {
            if showCamera { controls }
            renewalFooter
        }
        .padding(.horizontal,16)
        .padding(.top,showCamera ? 8 : 6)
        .padding(.bottom,4)
        .background {
            Rectangle().fill(Color(red:0.045,green:0.06,blue:0.075))
                .overlay { if showCamera { Rectangle().fill(.regularMaterial) } }
                .ignoresSafeArea(edges:.bottom)
        }
        .overlay(alignment:.top) {
            if showCamera { Rectangle().fill(.white.opacity(0.08)).frame(height:1) }
        }
        .fixedSize(horizontal:false,vertical:true)
    }
    private var renewalFooter:some View {
        TimelineView(.periodic(from:.now,by:30)) { tick in
            let urgent=signingExpiry.map{SigningExpiry.shouldRenew(until:$0,now:tick.date)} ?? false
            HStack(spacing:7) {
                Image(systemName:urgent ? "clock.badge.exclamationmark" : "clock")
                    .font(.caption)
                    .foregroundStyle(urgent ? Color.orange : Color.white.opacity(0.55))
                if let expiry=signingExpiry {
                    VStack(alignment:.leading,spacing:2) {
                        Text(SigningExpiry.remaining(until:expiry,now:tick.date))
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(urgent ? Color.orange : Color.white.opacity(0.84))
                        Text("Hết hạn: \(expiry.formatted(.dateTime.day(.twoDigits).month(.twoDigits).year().hour(.twoDigits(amPM:.omitted)).minute(.twoDigits).locale(Locale(identifier:"vi_VN"))))")
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.62))
                        if urgent {Text("Cắm cáp để gia hạn").font(.caption2).foregroundStyle(.orange)}
                    }.monospacedDigit()
                } else {
                    Text("Hết hạn ký: Không xác định")
                        .font(.caption2).foregroundStyle(.white.opacity(0.68))
                }
            }
            .padding(.vertical,4)
            .frame(maxWidth:.infinity)
            .accessibilityElement(children:.combine)
        }
    }
    private var header:some View {HStack(spacing:11){Image("BrandIcon").resizable().scaledToFit().frame(width:46,height:46).clipShape(RoundedRectangle(cornerRadius:13));VStack(alignment:.leading,spacing:2){Text("LaneView").font(.system(.title2,design:.default,weight:.semibold));Text(hudOnly ? "HUD · GPS" : mapOnly ? "Bản đồ · Apple Maps" : sourceName).font(.caption).foregroundStyle(.secondary)};Spacer();Button{showInfo=true}label:{Image(systemName:"info").font(.headline).frame(width:28,height:28)}.buttonStyle(.glass).foregroundStyle(.white).accessibilityLabel("Thông tin")}}
    private func cameraPanel(height:CGFloat,frame:RoadFrame?)->some View {VStack(alignment:.leading,spacing:10){
        HStack {
            Label("Camera",systemImage:"video").font(.headline)
            Spacer()
            Circle()
                .fill(active ? mint : connecting ? Color.yellow : Color.gray)
                .frame(width:9,height:9)
                .padding(5)
                .accessibilityLabel(active ? "Camera đang hoạt động" : connecting ? "Camera đang kết nối" : "Camera đang tắt")
        }
        ZStack {Color.black
            if selected && source == .phone {
                CameraPreview(service:camera)
                if let f=frame,LivePolicy.fresh(f.captured,at:Date(),limit:0.85){CameraDetectionOverlay(frame:f).allowsHitTesting(false)}
            }
            else if selected && source == .wifi {
                RTSPPreview(service:rtsp)
                if let f=frame,LivePolicy.fresh(f.captured,at:Date(),limit:1.0){CameraDetectionOverlay(frame:f).allowsHitTesting(false)}
            }
            if !active {VStack(spacing:10){if connecting {ProgressView().tint(.white)} else {Image(systemName:"video.slash").font(.system(size:32,weight:.light))};Text(selected ? status : "Camera đang tắt").font(.subheadline).multilineTextAlignment(.center).padding(.horizontal,8);if selected && source == .phone && !connecting && AVCaptureDevice.authorizationStatus(for:.video) == .denied {Button("Cấp quyền camera"){if let u=URL(string:UIApplication.openSettingsURLString){UIApplication.shared.open(u)}}.buttonStyle(.glass).foregroundStyle(.white)}}.foregroundStyle(.secondary)}
        }.frame(height:height).clipShape(RoundedRectangle(cornerRadius:19))
    }.padding(13).frame(maxWidth:.infinity,alignment:.leading).background(.white.opacity(0.055),in:RoundedRectangle(cornerRadius:26)).overlay{RoundedRectangle(cornerRadius:26).strokeBorder(.white.opacity(0.09),lineWidth:1)}}
    private func adasPanel(height:CGFloat,frame:RoadFrame?)->some View {
        let range=reading(frame)
        let minimum=reference
        let caution=range.map{r in minimum.map{r.lower<$0} ?? false} ?? false
        return VStack(alignment:.leading,spacing:10){
            HStack{Label("ADAS",systemImage:"sensor").font(.headline);Spacer();if thermalState == .serious {Label("Giảm tải",systemImage:"thermometer.medium").font(.caption2).foregroundStyle(.orange)};Image(systemName:frame != nil ? "circle.fill":"circle").foregroundStyle(frame != nil ? mint:Color.secondary).accessibilityLabel(frame != nil ? "Có kết quả nhận diện" : "Chưa có kết quả nhận diện")}
            RoadView(frame:frame,emptyMessage:!active ? (selected ? status : "Chờ camera") : source == .wifi ? rtsp.aiStatus : camera.aiFailed ? "AI chưa sẵn sàng" : "Đang nhận diện",caution:caution).equatable().frame(height:height).clipShape(RoundedRectangle(cornerRadius:18))
            HStack(spacing:8){metric("Tốc độ GPS",gps.currentSpeed.map{String($0)} ?? "—","km/h");metric("Khoảng cách ước tính",range.map{String(Int($0.metres.rounded()))} ?? "—","m").accessibilityHint("Số đo thử nghiệm, không dùng để quyết định phanh")}
            if let minimum=minimum {
                HStack {Text("Khoảng cách tối thiểu").foregroundStyle(.secondary);Spacer();Text("\(Int(minimum)) m").monospacedDigit().fontWeight(.semibold)}.font(.subheadline).accessibilityHint("Theo tốc độ trong điều kiện thuận lợi; biển báo và điều kiện thực tế được ưu tiên")
            }
            if caution {Label("Nên tăng khoảng cách",systemImage:"exclamationmark.triangle.fill").font(.subheadline.weight(.semibold)).foregroundStyle(.orange)}
            else if range==nil && active {Text(profiles[profileKey]?.validation == nil ? "Cần hiệu chuẩn" : "Chưa đo được khoảng cách").font(.caption).foregroundStyle(.secondary)}
        }.padding(13).frame(maxWidth:.infinity,alignment:.leading).background(.white.opacity(0.055),in:RoundedRectangle(cornerRadius:26)).overlay{RoundedRectangle(cornerRadius:26).strokeBorder(caution ? Color.orange.opacity(0.85) : .white.opacity(0.09),lineWidth:caution ? 2 : 1)}
    }
    private func metric(_ title:String,_ value:String,_ unit:String)->some View {VStack(alignment:.leading,spacing:4){Text(title).font(.caption2).foregroundStyle(.secondary).lineLimit(2);Text(value).font(.system(.title2,design:.default,weight:.semibold)).monospacedDigit().contentTransition(.numericText()).minimumScaleFactor(0.55).lineLimit(1).animation(reduceMotion ? nil:.easeInOut(duration:0.18),value:value);if !unit.isEmpty {Text(unit).font(.caption2).foregroundStyle(.secondary)}}.frame(maxWidth:.infinity,alignment:.leading).padding(9).background(.white.opacity(0.055),in:RoundedRectangle(cornerRadius:13))}
    private var controls:some View {GlassEffectContainer(spacing:12){HStack(spacing:12){Button{settings=true}label:{Label("Nguồn camera",systemImage:"wifi").font(.subheadline.weight(.semibold)).frame(maxWidth:.infinity).padding(.vertical,7)}.buttonStyle(.glass).foregroundStyle(.white);Button{if busy{stopCamera();if autoLog{log.stop()}}else if source == .phone{startPhone()}else {startWiFi(automatic:lastAutomatic)}}label:{Label(busy ? "Dừng":"Mở camera",systemImage:busy ? "stop.fill":"video.fill").font(.subheadline.weight(.semibold)).frame(maxWidth:.infinity).padding(.vertical,7)}.buttonStyle(.glassProminent).tint(.white).foregroundStyle(.black)}}}
    private var sourceSheet:some View {NavigationStack{Form{
        Section("Nguồn trực tiếp"){
            Button{startPhone();settings=false}label:{Label("Camera sau iPhone",systemImage:"iphone")}
            Text("Kết nối Wi-Fi JASSO và cấp quyền Mạng cục bộ. Có thể để trống URL. Chỉ thao tác khi xe đỗ.").font(.footnote).foregroundStyle(.secondary)
            TextField("rtsp://192.168.1.1:554/…",text:$urlText).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
            if urlError{Text("URL RTSP không hợp lệ. Dùng rtsp://địa-chỉ:port/đường-dẫn.").foregroundStyle(.red).font(.footnote)}
            Button{startWiFi(automatic:true)}label:{Label("Tự động kết nối JASSO",systemImage:"wifi")}
            Button{startWiFi(automatic:false)}label:{Label("Kết nối URL đã nhập",systemImage:"link")}
            Button("Mở Cài đặt iPhone"){if let u=URL(string:UIApplication.openSettingsURLString){UIApplication.shared.open(u)}}
        }
        Section("Tự dò RTSP & Nhật ký cam JASSO"){
            Text("Quét nhanh cổng 554/8554/80/8080 trên Wi-Fi camera để tìm đúng luồng RTSP, tự kết nối chạy ADAS và xuất log nếu cần phân tích.").font(.caption).foregroundStyle(.secondary)
            if discovery.scanning {
                HStack(spacing:10){
                    ProgressView()
                    Text(discovery.progress).font(.caption).foregroundStyle(.secondary)
                }
                Button("Hủy dò camera",role:.destructive){discovery.cancel()}
            } else {
                Button{
                    copiedDiscoveryLog=false
                    discovery.scan(preferredInput:urlText){found in
                        urlText=found.absoluteString
                        startWiFi(automatic:false)
                    }
                }label:{
                    Label("Tự dò RTSP & lấy log cam",systemImage:"dot.radiowaves.left.and.right")
                }
            }
            if !discovery.summary.isEmpty && !discovery.scanning {
                Text(discovery.summary)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(discovery.foundURL != nil ? mint : Color.orange)
            }
            if !discovery.logText.isEmpty {
                ScrollView{
                    Text(discovery.logText)
                        .font(.system(.caption2,design:.monospaced))
                        .foregroundStyle(.white.opacity(0.85))
                        .frame(maxWidth:.infinity,alignment:.leading)
                        .textSelection(.enabled)
                }
                .frame(maxHeight:140)
                Button{
                    UIPasteboard.general.string=discovery.logText
                    copiedDiscoveryLog=true
                }label:{
                    Label(copiedDiscoveryLog ? "Đã sao chép log dò cam" : "Sao chép log dò cam",systemImage:copiedDiscoveryLog ? "checkmark.circle" : "doc.on.doc")
                }
                ShareLink(item:discovery.logText){
                    Label("Chia sẻ log dò cam",systemImage:"square.and.arrow.up")
                }
            }
        }
        Section("Kết nối nâng cao"){
            Toggle("Ưu tiên TCP",isOn:$preferTCP)
            Toggle("Tự kết nối lại",isOn:$autoRecovery)
            Toggle("Chỉ xem video",isOn:$viewOnly)
            Picker("Bộ đệm",selection:$rtspCache){Text("350 ms · Thấp").tag(350);Text("700 ms · Ổn định").tag(700);Text("1.200 ms · Mạng yếu").tag(1200)}
            Text("Nếu AI không nhận ảnh, thử bật Chỉ xem video.").font(.caption).foregroundStyle(.secondary)
        }
        Section("Hiệu năng"){Toggle("Ưu tiên mát máy",isOn:$eco);Toggle("Ghi nhật ký khi mở camera",isOn:$autoLog);Text("Tự giảm tải AI khi máy nóng. Nhật ký không lưu video.").font(.caption).foregroundStyle(.secondary)}
    }.navigationTitle("Nguồn camera").toolbar{ToolbarItem(placement:.confirmationAction){Button("Xong"){settings=false}}}}}
    private var infoSheet:some View {NavigationStack {List {
        Section {VStack(spacing:9){Image("BrandIcon").resizable().scaledToFit().frame(width:76,height:76).clipShape(RoundedRectangle(cornerRadius:20));Text("LaneView").font(.title2.weight(.semibold));Text("\(appVersion) · HUD").font(.caption).foregroundStyle(.secondary);Text("dgkh05").font(.caption2).foregroundStyle(.secondary)}.frame(maxWidth:.infinity).padding(.vertical,8)}
        Section("Giới thiệu"){Text("LaneView hỗ trợ quan sát tốc độ GPS, bản đồ Apple Maps trên iPhone, làn đường và phương tiện bằng camera iPhone hoặc JASSO.").font(.subheadline);Text("Không thay thế quan sát của người lái, Honda SENSING hoặc hệ thống an toàn được chứng nhận. Chỉ thao tác khi xe đỗ.").font(.footnote).foregroundStyle(.secondary)}
        Section("CarPlay Companion & Bản đồ"){Text("Bật HUD trước khi mở Waze để chạy song song trên CarPlay. Tab Bản đồ dùng Apple Maps trực tiếp trên iPhone (không gồm cảnh báo camera của Waze), cho phép tìm điểm đến, xem lộ trình và chuyển thẳng sang Waze. Camera và AI dừng khi app ra nền; số đo khoảng cách sẽ xóa về —. Tắt HUD khi kết thúc chuyến đi.");Text(companion.message).font(.caption);Text(lastBackend).font(.caption)}
        Section("Hiệu năng"){Toggle("Ưu tiên mát máy",isOn:$eco);Text("\(thermalState == .nominal ? "Nhiệt độ bình thường" : thermalState == .fair ? "Máy đang ấm" : "Đang giới hạn tải")").font(.caption).foregroundStyle(.secondary)}
        Section("Honda City RS · Hiệu chuẩn"){
            Text("Mức tối thiểu tính theo tốc độ trong điều kiện thuận lợi. Tuân thủ biển báo và tăng khoảng cách khi đường xấu. Số đo và phần dự phòng chỉ là thử nghiệm, không bảo đảm độ chính xác hay dùng để quyết định phanh.").font(.footnote).foregroundStyle(.secondary)
            if let r=reading(currentFreshFrame){Text("Dự phòng thử nghiệm: \(Int(ceil(r.margin))) m").font(.caption).foregroundStyle(.secondary)}
            if let f=currentFreshFrame, (gps.currentSpeed ?? 0)<1 {let key=profileKey;NavigationLink{CalibrationView(sample:f,onSave:{p in guard key==profileKey else{return};saveProfile(p)})}label:{Label("Hiệu chuẩn từ ảnh hiện tại",systemImage:"scope")}}
            else {Text("Mở camera, đỗ xe và chờ ảnh AI để hiệu chuẩn.").font(.footnote).foregroundStyle(.secondary)}
            if let p=profiles[profileKey] {Text(String(format:"Phạm vi %.1f–%.1f m · sai số mốc giữa %.2f m",p.marks[0].metres,p.marks[2].metres,p.residual)).font(.caption);Text(p.validation == nil ? "Hồ sơ cũ · cần hiệu chuẩn lại 6 mốc" : "Đã kiểm tra mốc đất · chưa kiểm định xe thật").font(.caption);Button("Xóa hiệu chuẩn nguồn này",role:.destructive){profiles.removeValue(forKey:profileKey);persistProfiles()}}
            Toggle("Cảnh báo thử nghiệm",isOn:$experimentalWarning).disabled((gps.currentSpeed ?? 0)>1);Text("Chỉ bật khi kiểm thử có hành khách. Không dùng cảnh báo để quyết định phanh.").font(.caption).foregroundStyle(.secondary);Text("Kích thước xe tham khảo 4,589 m × 1,748 m × 1,467 m (City RS bản 2023). Đo vị trí lắp camera thực tế; không suy ra từ chiều dài xe.").font(.footnote).foregroundStyle(.secondary)
        }
        Section("Nhật ký kiểm thử"){
            Button{if log.recording {log.stop()}else{log.start();log.event("camera_status",["source":sourceName,"state":status])}}label:{Label(log.recording ? "Dừng và lưu nhật ký":"Bắt đầu ghi nhật ký",systemImage:log.recording ? "stop.circle":"record.circle")}
            Text(log.message).font(.caption).foregroundStyle(.secondary)
            if let url=log.latest,!log.recording {ShareLink(item:url){Label("Xuất nhật ký gần nhất",systemImage:"square.and.arrow.up")}}
            if let f=currentFreshFrame {Button{saveDiagnosticImage(f)}label:{Label("Lưu ảnh thử nghiệm hiện tại",systemImage:"camera")}}
            if let url=diagnosticImage {ShareLink(item:url){Label("Chia sẻ ảnh thử nghiệm",systemImage:"photo")}}
            Text("Lưu số đo, kết quả AI, nhiệt độ và lỗi kết nối trên máy; không tự lưu video, âm thanh, tọa độ hay URL camera. Ảnh chỉ lưu khi bạn chọn. Tối đa 2 MB mỗi phiên, 5 phiên.").font(.caption).foregroundStyle(.secondary)
        }
        Section("Cập nhật"){if let u=URL(string:"https://github.com/dgkh0534/LaneView_iOS/actions") {Link("Bản build trên GitHub",destination:u)};Text("Cài đè IPA bằng Sideloadly với cùng Apple ID và Bundle ID.").font(.caption).foregroundStyle(.secondary)}
    }.navigationTitle("Thông tin").navigationBarTitleDisplayMode(.inline).toolbar{ToolbarItem(placement:.confirmationAction){Button("Xong"){showInfo=false}}}}}
    private func saveDiagnosticImage(_ f:RoadFrame){
        guard let data=UIImage(cgImage:f.image).jpegData(compressionQuality:0.85) else{return}
        let url=FileManager.default.temporaryDirectory.appendingPathComponent("LaneView-test.jpg")
        do {try data.write(to:url,options:.atomic);diagnosticImage=url}catch{diagnosticImage=nil}
    }
    private func canStart()->Bool {if ProcessInfo.processInfo.thermalState == .critical {thermalAlert=true;return false};return true}
    private func startWiFi(automatic:Bool){
        guard canStart() else{return}
        let plan=SmartConnectPolicy.candidates(input:urlText,saved:UserDefaults.standard.string(forKey:"laneview.lastRTSP"),automatic:automatic,preferTCP:preferTCP,cache:rtspCache)
        guard !plan.isEmpty else{urlError=true;settings=true;return}
        urlError=false;lastAutomatic=automatic;stopCamera();source = .wifi;activeURL="";selected=true;settings=false;gps.start(background:companion.enabled);UIApplication.shared.isIdleTimerDisabled=true;rtsp.setEco(eco)
        rtsp.onDiagnostic={ [weak log] event,values in log?.event(event,values) }
        if autoLog && !log.recording {log.start()}
        log.event("camera_start",["source":"JASSO","automatic":automatic,"candidates":plan.count,"view_only":viewOnly]);rtsp.start(plan,viewOnly:viewOnly,autoRecovery:autoRecovery)
    }
    private func startPhone(){guard canStart() else{return};stopCamera();source = .phone;activeURL="";selected=true;gps.start(background:companion.enabled);UIApplication.shared.isIdleTimerDisabled=true;camera.setEco(eco);if autoLog && !log.recording {log.start()};camera.start();log.event("camera_start",["source":"iPhone"])}
    private func releaseIdle(){if !companion.hudActive && !mapOnly {gps.stop()};UIApplication.shared.isIdleTimerDisabled=false}
    private func stopCamera(){
        if busy{log.event("camera_stop",["source":sourceName])}
        selected=false;camera.stop();rtsp.stop();releaseIdle()
        publishCompanion(force:true)
    }
    private func stopAll(){stopCamera();companion.stop();gps.stop()}
}

// Camera overlay uses exactly the same aspect-fit geometry as the preview.
// Highlights the single locked lead vehicle with clean Honda SENSING-style corner brackets.
struct CameraDetectionOverlay:View {
    let frame:RoadFrame
    var body:some View {Canvas {ctx,size in
        guard frame.aspect.isFinite,frame.aspect>0 else{return}
        let iw=min(size.width,size.height*CGFloat(frame.aspect)),ih=iw/CGFloat(frame.aspect)
        let ox=(size.width-iw)/2,oy=(size.height-ih)/2
        for b in frame.boxes {
            let r=CGRect(x:ox+b.x1*iw,y:oy+b.y1*ih,width:(b.x2-b.x1)*iw,height:(b.y2-b.y1)*ih)
            let corner=max(8,min(18,min(r.width,r.height)*0.28))
            ctx.fill(Path(roundedRect:r,cornerRadius:5),with:.color(sensingBlue.opacity(0.08)))
            ctx.stroke(Path(roundedRect:r,cornerRadius:5),with:.color(Color.white.opacity(0.28)),lineWidth:1)
            var brackets=Path()
            // Top-left
            brackets.move(to:CGPoint(x:r.minX,y:r.minY+corner));brackets.addLine(to:CGPoint(x:r.minX,y:r.minY));brackets.addLine(to:CGPoint(x:r.minX+corner,y:r.minY))
            // Top-right
            brackets.move(to:CGPoint(x:r.maxX-corner,y:r.minY));brackets.addLine(to:CGPoint(x:r.maxX,y:r.minY));brackets.addLine(to:CGPoint(x:r.maxX,y:r.minY+corner))
            // Bottom-left
            brackets.move(to:CGPoint(x:r.minX,y:r.maxY-corner));brackets.addLine(to:CGPoint(x:r.minX,y:r.maxY));brackets.addLine(to:CGPoint(x:r.minX+corner,y:r.maxY))
            // Bottom-right
            brackets.move(to:CGPoint(x:r.maxX-corner,y:r.maxY));brackets.addLine(to:CGPoint(x:r.maxX,y:r.maxY));brackets.addLine(to:CGPoint(x:r.maxX,y:r.maxY-corner))
            ctx.stroke(brackets,with:.color(sensingBlue),style:StrokeStyle(lineWidth:2.4,lineCap:.round,lineJoin:.round))
        }
    }.accessibilityHidden(true)}
}

// Honda SENSING / Civic-CRV inspired minimalist dark cluster schematic.
// Displays only stabilized observed lanes and the single locked closest in-lane lead vehicle;
// never fabricates lane lines or uncalibrated distances.
struct RoadView:View,Equatable {
    let frame:RoadFrame?
    let emptyMessage:String
    let caution:Bool
    static func ==(lhs:RoadView,rhs:RoadView)->Bool {
        lhs.frame?.captured == rhs.frame?.captured && lhs.emptyMessage == rhs.emptyMessage && lhs.caution == rhs.caution
    }
    var body:some View {ZStack(alignment:.topLeading) {
        Color(red:0.025,green:0.035,blue:0.05)
        if let f=frame {
            Canvas {ctx,size in
                let pad:CGFloat=14
                let w=max(1,size.width-pad*2)
                let roadBottom=max(pad+40,size.height-32)
                let h=max(1,roadBottom-pad)
                let egoCenter=CGPoint(x:size.width/2,y:size.height-20)
                let accentColor=caution ? Color.orange : sensingBlue

                // Subtle Honda Civic/CR-V cluster radial glow behind ego car.
                let glowRect=CGRect(x:0,y:0,width:size.width,height:size.height)
                ctx.fill(
                    Path(glowRect),
                    with:.radialGradient(
                        Gradient(colors:[
                            accentColor.opacity(caution ? 0.22 : 0.14),
                            Color.white.opacity(0.05),
                            Color.clear
                        ]),
                        center:CGPoint(x:size.width/2,y:size.height*0.86),
                        startRadius:8,
                        endRadius:max(size.width,size.height)*0.62
                    )
                )

                func p(_ q:Point)->CGPoint {
                    // Remap camera road y (0.36...0.96) smoothly across cluster height.
                    let normY=min(1.0,max(0.0,(q.y-0.34)/0.62))
                    return CGPoint(x:pad+q.x*w,y:pad+normY*h)
                }
                func trace(_ points:[Point])->Path {
                    var path=Path()
                    guard let first=points.first else{return path}
                    path.move(to:p(first))
                    if points.count>2 {
                        for i in 1..<(points.count-1) {
                            let a=p(points[i]),b=p(points[i+1])
                            path.addQuadCurve(to:CGPoint(x:(a.x+b.x)/2,y:(a.y+b.y)/2),control:a)
                        }
                    }
                    if let last=points.last {path.addLine(to:p(last))}
                    return path
                }

                if let lane=f.lanes {
                    var area=Path()
                    let points=lane.left+Array(lane.right.reversed())
                    for (i,q) in points.enumerated(){
                        if i==0{area.move(to:p(q))}else{area.addLine(to:p(q))}
                    }
                    area.closeSubpath()
                    ctx.fill(
                        area,
                        with:.linearGradient(
                            Gradient(colors:[
                                accentColor.opacity(0.02),
                                accentColor.opacity(caution ? 0.20 : 0.14)
                            ]),
                            startPoint:CGPoint(x:size.width/2,y:pad),
                            endPoint:CGPoint(x:size.width/2,y:roadBottom)
                        )
                    )
                    for side in [lane.left,lane.right] {
                        let lanePath=trace(side)
                        ctx.stroke(lanePath,with:.color(accentColor.opacity(0.24)),style:StrokeStyle(lineWidth:6,lineCap:.round,lineJoin:.round))
                        ctx.stroke(lanePath,with:.color(caution ? Color.orange : Color.white.opacity(0.92)),style:StrokeStyle(lineWidth:2.4,lineCap:.round,lineJoin:.round))
                    }
                } else {
                    for points in f.partialLanes {
                        ctx.stroke(trace(points),with:.color(Color.white.opacity(0.48)),style:StrokeStyle(lineWidth:1.8,lineCap:.round,lineJoin:.round,dash:[6,5]))
                    }
                }

                // Single locked lead vehicle + Honda SENSING forward radar cone.
                if let lead=f.boxes.first {
                    let leadPt=p(Point(x:lead.center,y:lead.y2))
                    let carY=min(egoCenter.y-30,max(pad+16,leadPt.y-10))
                    let leadCenter=CGPoint(x:leadPt.x,y:carY)
                    let carW=max(30,min(56,CGFloat(lead.x2-lead.x1)*w*1.15))
                    let carH=max(20,min(30,carW*0.56))

                    // Forward sensor cone from ego nose to locked lead vehicle.
                    var cone=Path()
                    cone.move(to:CGPoint(x:egoCenter.x-7,y:egoCenter.y-12))
                    cone.addLine(to:CGPoint(x:egoCenter.x+7,y:egoCenter.y-12))
                    cone.addLine(to:CGPoint(x:leadCenter.x+carW*0.42,y:leadCenter.y+carH*0.5))
                    cone.addLine(to:CGPoint(x:leadCenter.x-carW*0.42,y:leadCenter.y+carH*0.5))
                    cone.closeSubpath()
                    ctx.fill(
                        cone,
                        with:.linearGradient(
                            Gradient(colors:[
                                accentColor.opacity(caution ? 0.34 : 0.22),
                                accentColor.opacity(0.03)
                            ]),
                            startPoint:CGPoint(x:egoCenter.x,y:egoCenter.y-12),
                            endPoint:CGPoint(x:leadCenter.x,y:leadCenter.y+carH*0.5)
                        )
                    )

                    // Lead vehicle card with clean ring.
                    let rect=CGRect(x:leadCenter.x-carW/2,y:leadCenter.y-carH/2,width:carW,height:carH)
                    ctx.fill(Path(roundedRect:rect,cornerRadius:7),with:.color(caution ? Color.orange.opacity(0.24) : Color(red:0.10,green:0.16,blue:0.22)))
                    ctx.stroke(Path(roundedRect:rect,cornerRadius:7),with:.color(caution ? Color.orange : Color.white.opacity(0.90)),lineWidth:caution ? 1.8 : 1.1)
                    ctx.draw(
                        Text(Image(systemName:"car.rear.fill"))
                            .font(.system(size:max(13,min(19,carH*0.72)),weight:.medium))
                            .foregroundColor(caution ? Color.orange : Color.white),
                        at:leadCenter
                    )
                }

                // Centered Ego Car anchor at bottom center (Civic/CR-V cluster layout).
                var headlights=Path()
                headlights.move(to:CGPoint(x:egoCenter.x-10,y:egoCenter.y-10))
                headlights.addLine(to:CGPoint(x:egoCenter.x+10,y:egoCenter.y-10))
                headlights.addLine(to:CGPoint(x:egoCenter.x+24,y:egoCenter.y-34))
                headlights.addLine(to:CGPoint(x:egoCenter.x-24,y:egoCenter.y-34))
                headlights.closeSubpath()
                ctx.fill(
                    headlights,
                    with:.linearGradient(
                        Gradient(colors:[Color.white.opacity(0.18),Color.clear]),
                        startPoint:CGPoint(x:egoCenter.x,y:egoCenter.y-10),
                        endPoint:CGPoint(x:egoCenter.x,y:egoCenter.y-34)
                    )
                )
                let egoRect=CGRect(x:egoCenter.x-20,y:egoCenter.y-11,width:40,height:22)
                ctx.fill(Path(roundedRect:egoRect,cornerRadius:7),with:.color(Color(red:0.14,green:0.17,blue:0.22)))
                ctx.stroke(Path(roundedRect:egoRect,cornerRadius:7),with:.color(Color.white.opacity(0.75)),lineWidth:1)
                ctx.draw(
                    Text(Image(systemName:"car.rear.fill"))
                        .font(.system(size:14,weight:.semibold))
                        .foregroundColor(.white),
                    at:egoCenter
                )
            }
            if caution {
                Label("PHANH · Tăng khoảng cách",systemImage:"exclamationmark.triangle.fill")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.black)
                    .padding(.horizontal,10).padding(.vertical,5)
                    .background(Color.orange,in:Capsule())
                    .padding(8)
            } else if f.boxes.first != nil {
                HStack(spacing:5){
                    Circle().fill(sensingBlue).frame(width:6,height:6)
                    Text("Đang bám xe trước").font(.caption2.weight(.semibold)).foregroundStyle(.white.opacity(0.9))
                }
                .padding(.horizontal,9).padding(.vertical,5)
                .background(.black.opacity(0.62),in:Capsule())
                .padding(8)
            } else if f.boxes.isEmpty && f.lanes==nil && f.partialLanes.isEmpty {
                Text("Chưa thấy xe trước hoặc làn đường").font(.caption).foregroundStyle(.secondary).frame(maxWidth:.infinity,maxHeight:.infinity)
            } else if f.lanes==nil {
                Text(f.partialLanes.isEmpty ? "Chưa thấy làn đường" : "Chưa thấy đủ hai vạch làn").font(.caption2).foregroundStyle(.secondary).padding(.horizontal,9).padding(.vertical,5).background(.black.opacity(0.65),in:Capsule()).padding(8)
            }
        } else {
            VStack(spacing:8){Image(systemName:"road.lanes").font(.system(size:32,weight:.light));Text(emptyMessage).font(.caption)}.foregroundStyle(.secondary).frame(maxWidth:.infinity,maxHeight:.infinity)
        }
    }}
}
