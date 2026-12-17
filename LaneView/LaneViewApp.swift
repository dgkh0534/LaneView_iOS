import SwiftUI
import Combine
import UIKit
import AVFoundation
import WidgetKit

private let mint=Color(red:0.65,green:0.92,blue:0.82)
private let sensingBlue=Color(red:0.42,green:0.82,blue:1.0)
private let obsidianBg=Color(red:0.035,green:0.04,blue:0.048)
private let hairlineColor=Color.white.opacity(0.11)
@main struct LaneViewApp:App {var body:some Scene {WindowGroup {Dashboard().preferredColorScheme(.dark)}}}
struct Dashboard:View {
    enum Source:String {case phone, wifi}
    enum ViewMode:Int, CaseIterable {
        case hud = 0, map = 1, adas = 2, camera = 3
        var title:String {
            switch self {
            case .hud: return "HUD"
            case .map: return "Bản đồ"
            case .adas: return "ADAS"
            case .camera: return "Camera"
            }
        }
        var systemImage:String {
            switch self {
            case .hud: return "speedometer"
            case .map: return "map"
            case .adas: return "road.lanes"
            case .camera: return "video"
            }
        }
    }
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
    @AppStorage("laneview.keepBackground") private var keepBackground=true
    @State private var urlText=UserDefaults.standard.string(forKey:"laneview.lastRTSP") ?? ""
    @AppStorage("laneview.experimentalWarning") private var experimentalWarning=false
    @State private var diagnosticImage:URL?
    @State private var profiles:[String:RangeProfile] = (try? JSONDecoder().decode([String:RangeProfile].self,from:UserDefaults.standard.data(forKey:"laneview.rangeProfiles") ?? Data())) ?? [:]
    @State private var autoProfiles:[String:AutoCalibProfile] = (try? JSONDecoder().decode([String:AutoCalibProfile].self,from:UserDefaults.standard.data(forKey:"laneview.autoCalibProfiles") ?? Data())) ?? [:]
    @State private var autoCalib=AutoCalibrator()
    @State private var kinematicEngine=KinematicRangeEngine()
    @State private var kinematicOutput:KinematicRangeOutput?=nil
    @StateObject private var pitchMonitor=PitchMonitor()
    @AppStorage("laneview.autoCalibEnabled") private var autoCalibEnabled=true
    @AppStorage("laneview.autoCameraHeight") private var autoCameraHeight=1.25
    @AppStorage("laneview.autoSetback") private var autoSetback=1.80
    @AppStorage("laneview.imuPitchEnabled") private var imuPitchEnabled=false
    @AppStorage("laneview.wifiLatencyMs") private var wifiLatencyMs=280
    @State private var thermalAlert=false
    @State private var activeURL=""
    @State private var copiedDiscoveryLog=false
    @State private var userStartedCamera=false
    @State private var autoHealingWiFi=false
    @State private var resumeAfterBackground:(source:Source,automatic:Bool)? = nil
    private var hudOnly:Bool {mode == .hud}
    private var mapOnly:Bool {mode == .map}
    private var adasOnly:Bool {mode == .adas}
    private var showCamera:Bool {mode == .adas || mode == .camera}
    private var shouldKeepBackgroundGPS:Bool {companion.enabled || companion.hudActive || (keepBackground && (mapOnly || userStartedCamera || busy))}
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
    private func activeAutoProfile(for f:RoadFrame?)->AutoCalibProfile? {
        guard let p=autoProfiles[profileKey] else{return nil}
        if let f=f, (p.orientation != f.orientation || abs(f.aspect/p.aspect-1)>=0.03) { return nil }
        return p
    }
    private func hasActiveCalibration(for f:RoadFrame?)->Bool {
        profiles[profileKey]?.validation != nil || activeAutoProfile(for:f) != nil
    }
    private func reading(_ f:RoadFrame?,at now:Date=Date())->RangeReading? {
        // Never compute calibrated metric distance from coasted/held targets or lanes.
        guard let f=f,LivePolicy.fresh(f.captured,at:now,limit:1.5),!f.leadCoasted,!f.laneCoasted,source == .phone || rtsp.confirmedURL != nil else{return nil}
        if let k=kinematicOutput, k.captured == f.captured, k.profileKey == profileKey {
            return k.reading
        }
        if let p=profiles[profileKey], p.validation != nil {
            return p.reading(boxes:f.boxes,lane:f.lanes,aspect:f.aspect,orientation:f.orientation)
        }
        if let ap=activeAutoProfile(for:f) {
            return ap.reading(boxes:f.boxes,lane:f.lanes,aspect:f.aspect,orientation:f.orientation)
        }
        return nil
    }
    private func isCaution(for f:RoadFrame?,reading r:RangeReading?)->Bool {
        guard let r=r else{return false}
        let refCaution = reference.map{r.lower < $0} ?? false
        let kinematicDanger:Bool
        if let f=f, let k=kinematicOutput, k.captured == f.captured, k.profileKey == profileKey {
            kinematicDanger = (k.safetyLevel == .danger)
        } else {
            kinematicDanger = false
        }
        return refCaution || kinematicDanger
    }
    private func syncPitchMonitor() {
        if active && imuPitchEnabled {
            pitchMonitor.start()
        } else {
            pitchMonitor.stop()
        }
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
        let laneLive = frame?.lanes != nil
        let leadLive = r != nil || (frame?.boxes.contains(where: { $0.score >= 0.55 && $0.center > 0.25 && $0.center < 0.75 }) ?? false)
        let calibPct: Int? = (!hasActiveCalibration(for: frame) && autoCalibEnabled && active && autoCalib.progress > 0) ? Int((autoCalib.progress * 100).rounded()) : nil
        let state=LaneActivity.ContentState(
            distance:r.map{Int($0.metres.rounded())},
            margin:r.map{Int(ceil($0.margin))},
            speed:speed,
            reference:ref.map{Int($0)},
            caution:isCaution(for:frame,reading:r),
            source:r==nil ? "GPS" : sourceName,
            captured:(r != nil || laneLive || leadLive) ? frame?.captured : nil,
            speedCaptured:gps.currentFixDate,
            statusNote:note,
            laneActive:laneLive,
            leadPresent:leadLive,
            calibProgress:calibPct
        )
        companion.publish(state, force: force)
    }
    private func toggleHUD() {
        if companion.hudActive {
            companion.stop()
            if !mapOnly && !busy && !userStartedCamera { gps.stop() }
            else if gps.running { gps.setBackground(shouldKeepBackgroundGPS) }
            return
        }
        guard canStart() else { return }
        companion.startHUD()
        gps.start(background: companion.enabled || keepBackground)
        publishCompanion(force: true)
    }
    private func saveProfile(_ p:RangeProfile){profiles[profileKey]=p;persistProfiles();autoCalib.reset();kinematicEngine.reset();kinematicOutput=nil;log.event("calibration_saved",["source":sourceName,"check_error_m":p.residual,"min_m":p.marks[0].metres,"max_m":p.marks[2].metres])}
    private func persistProfiles(){if let d=try? JSONEncoder().encode(profiles){UserDefaults.standard.set(d,forKey:"laneview.rangeProfiles")}}
    private func persistAutoProfiles(){if let d=try? JSONEncoder().encode(autoProfiles){UserDefaults.standard.set(d,forKey:"laneview.autoCalibProfiles")}}
    private func updateAutoProfileGeometry(){
        guard let existing=autoProfiles[profileKey] else{return}
        autoProfiles[profileKey]=existing.updatedGeometry(cameraHeight:autoCameraHeight,setback:autoSetback)
        persistAutoProfiles()
    }
    private func recordFrame(){
        if let f=currentFreshFrame {
            if lastBackend != f.backend {lastBackend=f.backend;log.event("ai_backend",["backend":f.backend])}
            if autoCalibEnabled, profiles[profileKey]?.validation == nil, activeAutoProfile(for:f) == nil, (source == .phone || rtsp.confirmedURL != nil) {
                if let done=autoCalib.observe(
                    lane:f.lanes,
                    coasted:f.laneCoasted || f.leadCoasted,
                    speedKmh:gps.kmh,
                    aspect:f.aspect,
                    orientation:f.orientation,
                    source:source.rawValue,
                    cameraHeight:autoCameraHeight,
                    setback:autoSetback,
                    deviceLongEdgeFOVDeg:source == .phone ? camera.lensFOVDegrees : nil
                ) {
                    autoProfiles[profileKey]=done
                    persistAutoProfiles()
                    log.event("auto_calibration_saved",["source":sourceName,"horizon":done.horizon,"mad":done.horizonMAD])
                }
            }
            if source == .phone || rtsp.confirmedURL != nil {
                let baseLat = source == .wifi ? Double(max(0, min(600, wifiLatencyMs))) : 40.0
                let pitchRad = (active && imuPitchEnabled) ? pitchMonitor.pitchDeltaRadians : 0.0
                kinematicOutput = kinematicEngine.process(
                    frame: f,
                    sourceRaw: source.rawValue,
                    profileKey: profileKey,
                    sixMarkProfile: profiles[profileKey],
                    autoProfile: activeAutoProfile(for: f),
                    egoSpeedKmh: gps.kmh,
                    baseLatencyMs: baseLat,
                    pitchDeltaRad: pitchRad
                )
            } else {
                kinematicOutput = nil
            }
            log.observation(f,source:sourceName,speed:gps.kmh,range:estimated(f))
        } else {
            kinematicOutput = nil
        }
        publishCompanion()
    }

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
    private var status:String {
        if source == .wifi && discovery.scanning { return discovery.progress.isEmpty ? "Đang tự dò cam JASSO…" : discovery.progress }
        return source == .phone ? camera.status : rtsp.status
    }
    private var connecting:Bool {source == .phone ? camera.opening : (discovery.scanning || (rtsp.active && !rtsp.playing))}
    private var busy:Bool {source == .phone ? (camera.running || camera.opening) : (rtsp.active || discovery.scanning)}
    private var sourceName:String {source == .phone ? "iPhone" : "JASSO"}
    var body:some View {
        // The footer is a layout sibling, not an overlay: scrolling content
        // must never be drawn underneath the controls or signing reminder.
        VStack(spacing:0) {
            GeometryReader { geo in
                let landscape=geo.size.width>geo.size.height
                let evalTime = active ? freshnessTick : Date()
                let frame=freshFrame(at:evalTime)
                ScrollView { VStack(alignment:.leading,spacing:18){
                    VStack(alignment:.leading,spacing:12) {
                        header
                        Rectangle().fill(hairlineColor).frame(height:1)
                    }
                    if !companion.enabled && companion.message.hasPrefix("Không") {
                        Text(companion.message).font(.caption).foregroundStyle(.orange)
                    }
                    if hudOnly {
                        let r=reading(frame,at:evalTime)
                        DriverHUD(
                            speed:gps.currentSpeed,
                            speedTimestamp:gps.currentFixDate,
                            distance:r.map{Int($0.metres.rounded())},
                            caution:isCaution(for:frame,reading:r),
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
                        if showCamera { adasPanel(height:adasOnly ? max(240,min(460,geo.size.height*0.56)) : sideBySide ? max(145,geo.size.height-230) : max(150,min(220,geo.size.height*0.26)),frame:frame) }
                    }.frame(height:showCamera ? nil : 0,alignment:.top).clipped()
                }.padding(.horizontal,20).padding(.top,10).padding(.bottom,16)}
                    .scrollIndicators(.hidden)
                    .clipped()
            }.frame(maxWidth:.infinity,maxHeight:.infinity).clipped()
            bottomBar
        }.background { obsidianBg.ignoresSafeArea() }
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
            WidgetCenter.shared.reloadAllTimelines()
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
                let allowBg = UserDefaults.standard.object(forKey: "laneview.keepBackground") as? Bool ?? true
                if camera?.running == true || camera?.opening == true || rtsp?.active == true { gps.setBackground(allowBg) }
                else { gps.stop() }
            }
        }
        .onOpenURL { url in
            if url.scheme == "laneview" && url.host == "hud" { mode = .hud }
        }
        .onChange(of:settings){_,isOpen in
            if !isOpen {
                if !autoHealingWiFi { discovery.cancel() }
                copiedDiscoveryLog=false
            }
        }
        .onChange(of:mode){_,newMode in
            if newMode == .map {
                if !gps.running { gps.start(background: companion.enabled || companion.hudActive || keepBackground) }
                else { gps.setBackground(shouldKeepBackgroundGPS) }
            } else if !companion.hudActive && !busy && !userStartedCamera {
                gps.stop()
            }
        }
        .onChange(of:keepBackground){_,_ in
            if gps.running { gps.setBackground(shouldKeepBackgroundGPS) }
        }
        .onChange(of:gps.fixDate){_,_ in publishCompanion()}
        .onChange(of:gps.detail){_,_ in publishCompanion()}
        .onChange(of:eco){_,v in camera.setEco(v);rtsp.setEco(v)}
        .onChange(of:source){_,_ in autoCalib.reset();kinematicEngine.reset();kinematicOutput=nil;syncPitchMonitor()}
        .onChange(of:imuPitchEnabled){_,_ in syncPitchMonitor()}
        .onChange(of:active){_,_ in syncPitchMonitor()}
        .onChange(of:autoCameraHeight){_,_ in updateAutoProfileGeometry()}
        .onChange(of:autoSetback){_,_ in updateAutoProfileGeometry()}
        .onChange(of:camera.frame?.captured){_,_ in recordFrame()}
        .onChange(of:rtsp.frame?.captured){_,_ in recordFrame()}
        .onChange(of:camera.aiStatus){_,v in if source == .phone {log.event("ai_status",["source":"iPhone","state":v])}}
        .onChange(of:rtsp.aiStatus){_,v in if source == .wifi {log.event("ai_status",["source":"JASSO","state":v])}}
        .onChange(of:rtsp.status){_,v in if source == .wifi {log.event("camera_status",["source":"JASSO","state":v])}}
        .onChange(of:camera.status){_,v in if source == .phone {log.event("camera_status",["source":"iPhone","state":v])}}
        .onChange(of:phase){_,p in
            if p == .background {
                let shouldResumeCam = userStartedCamera || busy
                if shouldResumeCam {
                    resumeAfterBackground = (source: source, automatic: lastAutomatic)
                }
                let keepBg = companion.enabled || companion.hudActive || (keepBackground && (shouldResumeCam || mapOnly || gps.running))
                autoHealingWiFi = false
                discovery.cancel(); stopCamera(preserveBackground: keepBg); log.stop()
                if keepBg {
                    if !gps.running { gps.start(background: true) }
                    else { gps.setBackground(true) }
                    if companion.enabled {
                        let speed=gps.currentSpeed
                        let note=speed == nil ? gps.detail : nil
                        companion.publish(.gps(speed,captured:gps.currentFixDate,statusNote:note),force:true)
                    }
                } else {
                    gps.stop()
                }
            } else if p == .active {
                WidgetCenter.shared.reloadAllTimelines()
                signingExpiry=SigningExpiry.installed()
                thermalState=ProcessInfo.processInfo.thermalState
                if companion.hudActive {
                    let liveOK = companion.retryLiveActivityIfNeeded()
                    let bg = liveOK || keepBackground
                    if !gps.running { gps.start(background: bg) }
                    else { gps.setBackground(bg) }
                } else if mapOnly && !gps.running {
                    gps.start(background: keepBackground)
                }
                if let pending = resumeAfterBackground {
                    resumeAfterBackground = nil
                    if pending.source == .phone { startPhone() }
                    else { startWiFi(automatic: pending.automatic) }
                }
                publishCompanion(force:true)
            }
        }
        .onChange(of:camera.opening){_,opening in if !opening && !camera.running && source == .phone {if phase == .active { userStartedCamera = false }; releaseIdle()}}
        .onChange(of:camera.running){_,running in if !running && !camera.opening && source == .phone {if phase == .active { userStartedCamera = false }; releaseIdle()}}
        .onChange(of:rtsp.active){_,active in if !active && source == .wifi && !rtsp.active && !discovery.scanning && !autoHealingWiFi {if UIApplication.shared.applicationState == .active { userStartedCamera = false }; releaseIdle()}}
        .onDisappear{autoHealingWiFi=false;discovery.cancel();stopAll();gps.onUpdate=nil;companion.onEnded=nil}
    }
    private var modeTabs:some View {
        HStack(spacing:0) {
            ForEach(ViewMode.allCases,id:\.rawValue) { item in
                let isSelected = (mode == item)
                Button {
                    var transaction=Transaction(animation:nil)
                    transaction.disablesAnimations=true
                    withTransaction(transaction){mode = item}
                } label: {
                    VStack(spacing:6) {
                        Rectangle()
                            .fill(isSelected ? Color.white : Color.clear)
                            .frame(width:32,height:2)
                        Image(systemName:item.systemImage)
                            .font(.system(size:16,weight:isSelected ? .semibold : .regular))
                            .foregroundStyle(isSelected ? Color.white : Color.white.opacity(0.42))
                        Text(item.title)
                            .font(.system(size:11,weight:isSelected ? .semibold : .regular))
                            .foregroundStyle(isSelected ? Color.white : Color.white.opacity(0.46))
                            .lineLimit(1)
                    }
                    .padding(.bottom,4)
                    .frame(maxWidth:.infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
    }
    private var bottomBar:some View {
        VStack(spacing:0) {
            if showCamera {
                controls
                    .padding(.horizontal,20)
                    .padding(.top,12)
                    .padding(.bottom,10)
                Rectangle().fill(hairlineColor).frame(height:1)
            }
            modeTabs
                .padding(.horizontal,8)
                .padding(.bottom,4)
        }
        .background { obsidianBg.ignoresSafeArea(edges:.bottom) }
        .overlay(alignment:.top) {
            Rectangle().fill(hairlineColor).frame(height:1)
        }
        .fixedSize(horizontal:false,vertical:true)
    }
    private var renewalInfoRow:some View {
        TimelineView(.periodic(from:.now,by:30)) { tick in
            let urgent=signingExpiry.map{SigningExpiry.shouldRenew(until:$0,now:tick.date)} ?? false
            HStack {
                Text("Hạn ký Sideloadly")
                    .font(.subheadline)
                Spacer()
                if let expiry=signingExpiry {
                    let daysText = SigningExpiry.remainingDays(until:expiry,now:tick.date)
                    Text(urgent ? "\(daysText) · Cắm cáp gia hạn" : daysText)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(urgent ? Color.orange : Color.secondary)
                        .monospacedDigit()
                } else {
                    Text("Không xác định")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
    private var brandWordmark:some View {
        HondaSensingWordmark(height:13)
    }
    private var header:some View {
        HStack(spacing:11) {
            Image("BrandIcon")
                .resizable()
                .scaledToFit()
                .frame(width:36,height:36)
                .clipShape(RoundedRectangle(cornerRadius:8))
            brandWordmark
            Spacer()
            if showCamera {
                Button(action:toggleHUD) {
                    HStack(spacing:5) {
                        Image(systemName:"power")
                            .font(.system(size:14,weight:.semibold))
                            .foregroundStyle(companion.hudActive ? mint : Color.white.opacity(0.40))
                        Text("HUD")
                            .font(.system(size:12,weight:.semibold))
                            .tracking(0.8)
                            .foregroundStyle(companion.hudActive ? Color.white : Color.white.opacity(0.46))
                    }
                    .padding(.horizontal,4)
                    .padding(.vertical,6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(companion.hudActive ? "Tắt HUD" : "Bật HUD")
            }
            Button{showInfo=true} label: {
                let urgent = signingExpiry.map { SigningExpiry.shouldRenew(until: $0, now: Date()) } ?? false
                Image(systemName:"info.circle")
                    .font(.system(size:18,weight:.regular))
                    .foregroundStyle(.white.opacity(0.68))
                    .frame(width:30,height:30)
                    .overlay(alignment:.topTrailing) {
                        if urgent {
                            Circle().fill(Color.orange).frame(width:6,height:6).offset(x:-2,y:3)
                        }
                    }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Thông tin")
        }
    }
    private func cameraPanel(height:CGFloat,frame:RoadFrame?)->some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Text("CAMERA")
                    .font(.caption2.weight(.semibold))
                    .tracking(1.2)
                    .foregroundStyle(.white.opacity(0.52))
                Spacer()
                Circle()
                    .fill(active ? mint : connecting ? Color.yellow : Color.white.opacity(0.20))
                    .frame(width:8,height:8)
                    .accessibilityLabel(active ? "Camera đang hoạt động" : connecting ? "Camera đang kết nối" : "Camera đang tắt")
            }
            ZStack {
                Color.black
                if selected && source == .phone {
                    CameraPreview(service:camera)
                    if let f=frame,LivePolicy.fresh(f.captured,at:Date(),limit:0.85){CameraDetectionOverlay(frame:f).allowsHitTesting(false)}
                } else if selected && source == .wifi {
                    RTSPPreview(service:rtsp)
                    if let f=frame,LivePolicy.fresh(f.captured,at:Date(),limit:1.0){CameraDetectionOverlay(frame:f).allowsHitTesting(false)}
                }
                if !active {
                    VStack(spacing:10) {
                        if connecting {
                            ProgressView().tint(.white)
                        } else {
                            Image(systemName:"video.slash")
                                .font(.system(size:26,weight:.light))
                                .foregroundStyle(.white.opacity(0.38))
                        }
                        Text(selected ? status : "Chưa bật camera")
                            .font(.footnote)
                            .multilineTextAlignment(.center)
                            .foregroundStyle(.white.opacity(0.55))
                            .padding(.horizontal,12)
                        if selected && source == .phone && !connecting && AVCaptureDevice.authorizationStatus(for:.video) == .denied {
                            Button("Cấp quyền camera") {
                                if let u=URL(string:UIApplication.openSettingsURLString){UIApplication.shared.open(u)}
                            }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal,12)
                            .padding(.vertical,6)
                            .overlay { RoundedRectangle(cornerRadius:6).strokeBorder(.white.opacity(0.24),lineWidth:1) }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .frame(height:height)
            .clipShape(RoundedRectangle(cornerRadius:8))
            .overlay { RoundedRectangle(cornerRadius:8).strokeBorder(hairlineColor,lineWidth:1) }
            if mode == .camera {
                Rectangle().fill(hairlineColor).frame(height:1).padding(.top,6)
            }
        }
        .frame(maxWidth:.infinity,alignment:.leading)
    }
    private func adasPanel(height:CGFloat,frame:RoadFrame?)->some View {
        let range=reading(frame)
        let minimum=reference
        return VStack(alignment:.leading,spacing:14) {
            HStack {
                Text("ADAS")
                    .font(.caption2.weight(.semibold))
                    .tracking(1.2)
                    .foregroundStyle(.white.opacity(0.52))
                Spacer()
                if thermalState == .serious {
                    Text("GIẢM TẢI")
                        .font(.caption2.weight(.semibold))
                        .tracking(1.0)
                        .foregroundStyle(.orange)
                }
                Circle()
                    .fill(frame != nil ? mint : Color.white.opacity(0.20))
                    .frame(width:8,height:8)
                    .accessibilityLabel(frame != nil ? "Có kết quả nhận diện" : "Chưa có kết quả nhận diện")
            }
            RoadView(frame:frame,cameraActive:active,speedKmh:gps.currentSpeed,distanceMetres:range.map{Int($0.metres.rounded())},caution:isCaution(for:frame,reading:range))
                .frame(height:height)
                .clipShape(RoundedRectangle(cornerRadius:8))
                .overlay { RoundedRectangle(cornerRadius:8).strokeBorder(hairlineColor,lineWidth:1) }
            Rectangle().fill(hairlineColor).frame(height:1)
            // Clean 2-column numeric readout (units km/h and m are self-explanatory, no caption clutter)
            HStack(alignment:.center,spacing:0) {
                telemetryValue(value:gps.currentSpeed.map{String($0)} ?? "—",unit:"km/h",alignment:.leading,accessibilityName:"Tốc độ GPS")
                    .frame(maxWidth:.infinity,alignment:.leading)
                Rectangle().fill(hairlineColor).frame(width:1,height:34).padding(.horizontal,16)
                telemetryValue(value:range.map{String(Int($0.metres.rounded()))} ?? "—",unit:"m",alignment:.trailing,accessibilityName:"Khoảng cách")
                    .frame(width:132,alignment:.trailing)
                    .accessibilityHint("Số đo thử nghiệm, không dùng để quyết định phanh")
            }
            if let minimum=minimum {
                Rectangle().fill(hairlineColor).frame(height:1)
                HStack {
                    Text("Khoảng cách tối thiểu").foregroundStyle(.white.opacity(0.52))
                    Spacer()
                    Text("\(Int(minimum)) m").monospacedDigit().fontWeight(.semibold).foregroundStyle(.white)
                }
                .font(.subheadline)
                .accessibilityHint("Theo tốc độ trong điều kiện thuận lợi; biển báo và điều kiện thực tế được ưu tiên")
            }
            if range==nil && active && !hasActiveCalibration(for:frame) {
                if autoCalibEnabled && autoCalib.progress > 0 {
                    HStack(spacing:10) {
                        Text("Tự hiệu chuẩn")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.56))
                            .lineLimit(1)
                        GeometryReader { bar in
                            ZStack(alignment:.leading) {
                                Capsule().fill(Color.white.opacity(0.12))
                                Capsule().fill(mint)
                                    .frame(width:max(3,bar.size.width*CGFloat(autoCalib.progress)))
                            }
                        }
                        .frame(height:3)
                        Text("\(Int((autoCalib.progress*100).rounded()))%")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.white.opacity(0.76))
                    }
                    .frame(height:18)
                } else {
                    Text(autoCalibEnabled ? autoCalib.lastHint : "Chưa hiệu chuẩn")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.48))
                        .lineLimit(1)
                }
            }
        }
        .frame(maxWidth:.infinity,alignment:.leading)
    }
    private func telemetryValue(value:String,unit:String,alignment:HorizontalAlignment,accessibilityName:String)->some View {
        HStack(alignment:.lastTextBaseline,spacing:5) {
            if alignment == .trailing { Spacer(minLength:0) }
            Text(value)
                .font(.system(size:32,weight:.medium,design:.default))
                .monospacedDigit()
                .contentTransition(.numericText())
                .minimumScaleFactor(0.6)
                .lineLimit(1)
                .foregroundStyle(.white)
                .animation(reduceMotion ? nil:.easeInOut(duration:0.18),value:value)
            if !unit.isEmpty {
                Text(unit)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.48))
            }
            if alignment == .leading { Spacer(minLength:0) }
        }
        .accessibilityElement(children:.combine)
        .accessibilityLabel("\(accessibilityName) \(value) \(unit)")
    }
    private var controls:some View {
        GeometryReader { rowGeo in
            let gap:CGFloat = 10
            let secondaryW = max(110, (rowGeo.size.width - gap) * 0.36)
            HStack(spacing:gap) {
                Button { settings=true } label: {
                    Text("Nguồn")
                        .font(.subheadline.weight(.medium))
                        .frame(width:secondaryW,height:46)
                        .foregroundStyle(.white)
                        .overlay {
                            RoundedRectangle(cornerRadius:8)
                                .strokeBorder(.white.opacity(0.24),lineWidth:1)
                        }
                }
                .buttonStyle(.plain)

                Button {
                    if busy {
                        autoHealingWiFi=false;discovery.cancel();userStartedCamera=false;resumeAfterBackground=nil;stopCamera();if autoLog{log.stop()}
                    } else if source == .phone {
                        startPhone()
                    } else {
                        startWiFi(automatic:lastAutomatic)
                    }
                } label: {
                    Text(busy ? "Dừng" : "Mở camera")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth:.infinity)
                        .frame(height:46)
                        .background(Color.white,in:RoundedRectangle(cornerRadius:8))
                        .foregroundStyle(.black)
                }
                .buttonStyle(.plain)
            }
        }
        .frame(height:46)
    }
    private var sourceSheet:some View {NavigationStack{Form{
        Section("Nguồn trực tiếp"){
            Button{startPhone();settings=false}label:{Label("Camera sau iPhone",systemImage:"iphone")}
            Text("Kết nối Wi-Fi JASSO và cấp quyền Mạng cục bộ. Có thể để trống URL — app tự dò đúng luồng RTSP/HTTP của cam JASSO và tự kết nối lại khi mất tín hiệu.").font(.footnote).foregroundStyle(.secondary)
            TextField("rtsp://192.168.1.1:554/…",text:$urlText).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
            if urlError{Text("URL RTSP không hợp lệ. Dùng rtsp://địa-chỉ:port/đường-dẫn.").foregroundStyle(.red).font(.footnote)}
            Button{startWiFi(automatic:true)}label:{Label("Tự động kết nối JASSO",systemImage:"wifi")}
            Button{startWiFi(automatic:false)}label:{Label("Kết nối URL đã nhập",systemImage:"link")}
            Button("Mở Cài đặt iPhone"){if let u=URL(string:UIApplication.openSettingsURLString){UIApplication.shared.open(u)}}
        }
        Section("Tự dò RTSP & Nhật ký cam JASSO"){
            Text("Quét tuần tự cổng Wi-Fi cam JASSO (554/8080/80/8554 + API Viidure), tự bắt đúng đường dẫn RTSP/MJPEG và tự kết nối chạy ADAS.").font(.caption).foregroundStyle(.secondary)
            if discovery.scanning {
                HStack(spacing:10){
                    ProgressView()
                    Text(discovery.progress).font(.caption).foregroundStyle(.secondary)
                }
                Button("Hủy dò camera",role:.destructive){autoHealingWiFi=false;discovery.cancel()}
            } else {
                Button{
                    copiedDiscoveryLog=false
                    autoHealingWiFi=false
                    discovery.scan(preferredInput:urlText){found in
                        connectDiscoveredStream(found)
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
            Toggle("Tự sửa lỗi & kết nối lại",isOn:$autoRecovery)
            Toggle("Chỉ xem video",isOn:$viewOnly)
            Picker("Bộ đệm",selection:$rtspCache){Text("350 ms · Thấp").tag(350);Text("700 ms · Ổn định").tag(700);Text("1.200 ms · Mạng yếu").tag(1200)}
            Text("Khi mất kết nối hoặc đổi token, app tự dò lại luồng cam. Nếu AI không nhận ảnh, thử bật Chỉ xem video.").font(.caption).foregroundStyle(.secondary)
        }
        Section("Hiệu năng"){Toggle("Chạy nền khi thoát màn hình chính",isOn:$keepBackground);Toggle("Ưu tiên mát máy",isOn:$eco);Toggle("Ghi nhật ký khi mở camera",isOn:$autoLog);Text("Giữ GPS và HUD Live Activity chạy nền khi ra màn hình chính; camera tự mở lại khi quay về ứng dụng.").font(.caption).foregroundStyle(.secondary)}
    }.navigationTitle("Nguồn camera").toolbar{ToolbarItem(placement:.confirmationAction){Button("Xong"){settings=false}}}}}
    private var infoSheet:some View {NavigationStack {List {
        Section {VStack(spacing:9){Image("BrandIcon").resizable().scaledToFit().frame(width:76,height:76).clipShape(RoundedRectangle(cornerRadius:20));HondaSensingWordmark(height:16);Text("\(appVersion) · HUD").font(.caption).foregroundStyle(.secondary);Text("dgkh05").font(.caption2).foregroundStyle(.secondary)}.frame(maxWidth:.infinity).padding(.vertical,8)}
        Section("Giới thiệu"){renewalInfoRow;Text("LaneView hỗ trợ quan sát tốc độ GPS, bản đồ Apple Maps trên iPhone, làn đường và phương tiện bằng camera iPhone hoặc JASSO.").font(.subheadline);Text("Không thay thế quan sát của người lái, Honda SENSING hoặc hệ thống an toàn được chứng nhận. Chỉ thao tác khi xe đỗ.").font(.footnote).foregroundStyle(.secondary)}
        Section("Chạy nền & CarPlay"){Toggle("Chạy nền khi thoát màn hình chính",isOn:$keepBackground);Text("Khi bật, GPS và Live Activity HUD vẫn chạy nền lúc thoát ra màn hình chính hoặc mở Waze; camera iPhone/JASSO tạm nghỉ theo giới hạn iOS rồi tự mở lại khi quay về LaneView. Để hiện trên CarPlay: vào Cài đặt → Cài đặt chung → CarPlay → chọn xe → bật Tiện ích (thêm LaneView HUD) và Hoạt động trực tiếp, sau đó bấm Bật HUD trong ứng dụng.");Text(companion.message).font(.caption);Text(lastBackend).font(.caption)}
        Section("Hiệu năng"){Toggle("Ưu tiên mát máy",isOn:$eco);Text("\(thermalState == .nominal ? "Nhiệt độ bình thường" : thermalState == .fair ? "Máy đang ấm" : "Đang giới hạn tải")").font(.caption).foregroundStyle(.secondary)}
        Section("Honda City RS · Hiệu chuẩn"){
            Toggle("Tự hiệu chuẩn khi chạy",isOn:$autoCalibEnabled)
            if autoCalibEnabled {
                Stepper(value:$autoCameraHeight,in:0.90...2.20,step:0.05) {
                    HStack {
                        Text("Độ cao camera")
                        Spacer()
                        Text(String(format:"%.2f m",autoCameraHeight)).monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                Stepper(value:$autoSetback,in:0.50...3.00,step:0.10) {
                    HStack {
                        Text("Lùi tới cản trước")
                        Spacer()
                        Text(String(format:"%.1f m",autoSetback)).monospacedDigit().foregroundStyle(.secondary)
                    }
                }
            }
            if let p=profiles[profileKey], p.validation != nil {
                HStack {
                    Text("Trạng thái")
                    Spacer()
                    Text(String(format:"6 mốc · %.0f–%.0f m",p.marks[0].metres,p.marks[2].metres)).foregroundStyle(.secondary)
                }.font(.subheadline)
            } else if let ap=autoProfiles[profileKey] {
                HStack {
                    Text("Trạng thái")
                    Spacer()
                    Text("Tự hiệu chuẩn · chân trời \(Int((ap.horizon*100).rounded()))%").foregroundStyle(.secondary)
                }.font(.subheadline)
            } else if autoCalibEnabled && autoCalib.progress > 0 {
                HStack {
                    Text("Trạng thái")
                    Spacer()
                    Text("Đang gom làn · \(Int((autoCalib.progress*100).rounded()))%").foregroundStyle(.secondary)
                }.font(.subheadline)
            } else {
                HStack {
                    Text("Trạng thái")
                    Spacer()
                    Text("Chưa hiệu chuẩn").foregroundStyle(.secondary)
                }.font(.subheadline)
            }
            if let f=currentFreshFrame, (gps.currentSpeed ?? 0)<1 {
                let key=profileKey
                NavigationLink{CalibrationView(sample:f,onSave:{p in guard key==profileKey else{return};saveProfile(p)})}label:{Label("Hiệu chuẩn thủ công (6 mốc)",systemImage:"scope")}
            }
            Group {
                Toggle("Bù góc chúi xe (IMU)",isOn:$imuPitchEnabled)
                Stepper(value:$wifiLatencyMs,in:0...600,step:20) {
                    HStack {
                        Text("Trừ hao độ trễ JASSO")
                        Spacer()
                        Text("\(wifiLatencyMs) ms").monospacedDigit().foregroundStyle(.secondary)
                    }
                }
            }
            if autoProfiles[profileKey] != nil || profiles[profileKey] != nil || autoCalib.progress > 0 {
                Button("Hiệu chuẩn lại nguồn này",role:.destructive){
                    profiles.removeValue(forKey:profileKey);persistProfiles()
                    autoProfiles.removeValue(forKey:profileKey);persistAutoProfiles()
                    autoCalib.reset()
                    kinematicEngine.reset()
                    kinematicOutput=nil
                }
            }
            Toggle("Cảnh báo thử nghiệm",isOn:$experimentalWarning).disabled((gps.currentSpeed ?? 0)>1)
            Text("Tự hiệu chuẩn gom đường chân trời khi chạy thẳng >15 km/h; bộ lọc Kalman 1D + bù trễ và đo lai giúp giảm nhiễu và bù độ trễ luồng cam. Chỉ bật bù IMU khi iPhone gắn cố định trên giá đỡ.").font(.footnote).foregroundStyle(.secondary)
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
    private func connectDiscoveredStream(_ found:URL){
        urlText=found.absoluteString
        let scheme=found.scheme?.lowercased() ?? ""
        if (scheme == "rtsp" && SmartConnectPolicy.canPersist(found)) || (scheme == "http" && found.user == nil && found.password == nil) {
            UserDefaults.standard.set(found.absoluteString,forKey:"laneview.lastRTSP")
        }
        autoHealingWiFi=false
        let clampedCache=max(200,min(1500,rtspCache))
        let plan:[CameraCandidate] = scheme == "http"
            ? [CameraCandidate(url:found,tcp:true,cache:clampedCache)]
            : [CameraCandidate(url:found,tcp:preferTCP,cache:clampedCache),CameraCandidate(url:found,tcp:!preferTCP,cache:clampedCache)]
        launchWiFiPlan(plan,automatic:true,allowSelfHeal:false)
    }
    private func launchWiFiPlan(_ plan:[CameraCandidate],automatic:Bool,allowSelfHeal:Bool){
        guard canStart(),!plan.isEmpty else{return}
        urlError=false;lastAutomatic=automatic;stopCamera(preserveBackground:true);source = .wifi;activeURL="";selected=true;userStartedCamera=true;resumeAfterBackground=nil;settings=false;gps.start(background:companion.enabled || companion.hudActive || keepBackground);UIApplication.shared.isIdleTimerDisabled=true;rtsp.setEco(eco)
        rtsp.onDiagnostic={ [weak log] event,values in log?.event(event,values) }
        rtsp.onExhausted = (allowSelfHeal && autoRecovery) ? {
            guard !autoHealingWiFi, UIApplication.shared.applicationState == .active else { return }
            runSelfHealingWiFiScan()
        } : nil
        if autoLog && !log.recording {log.start()}
        log.event("camera_start",["source":"JASSO","automatic":automatic,"candidates":plan.count,"view_only":viewOnly]);rtsp.start(plan,viewOnly:viewOnly,autoRecovery:autoRecovery)
    }
    private func runSelfHealingWiFiScan(){
        guard canStart() else { return }
        autoHealingWiFi=true
        source = .wifi
        selected=true
        userStartedCamera=true
        settings=false
        rtsp.onExhausted=nil
        rtsp.stop()
        rtsp.status="Đang tự dò lại cam JASSO…"
        gps.start(background:companion.enabled || companion.hudActive || keepBackground)
        UIApplication.shared.isIdleTimerDisabled=true
        discovery.scan(preferredInput:urlText,onFound:{ found in
            connectDiscoveredStream(found)
        },onFinished:{ found in
            autoHealingWiFi=false
            if found == nil {
                rtsp.status=discovery.summary.isEmpty ? "Chưa tìm thấy luồng JASSO · mở Nguồn camera để xem log" : discovery.summary
                if UIApplication.shared.applicationState == .active { userStartedCamera = false }
                releaseIdle()
            }
        })
    }
    private func startWiFi(automatic:Bool){
        guard canStart() else{return}
        let trimmed=urlText.trimmingCharacters(in:.whitespacesAndNewlines)
        let saved=UserDefaults.standard.string(forKey:"laneview.lastRTSP")
        // If user entered or saved a direct local HTTP MJPEG stream discovered from JASSO, open it directly.
        if !trimmed.isEmpty, let direct=URL(string:trimmed), direct.scheme?.lowercased() == "http", let h=direct.host, !h.isEmpty {
            launchWiFiPlan([CameraCandidate(url:direct,tcp:true,cache:max(200,min(1500,rtspCache)))],automatic:automatic,allowSelfHeal:automatic)
            return
        }
        // When tapping "Tự động kết nối JASSO" with no saved/entered URL yet, run deep Wi-Fi discovery first
        // so it locks straight onto JASSO's real RTSP/HTTP endpoint instead of guessing 3 generic paths.
        let savedTrimmed = (saved ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if automatic && trimmed.isEmpty && savedTrimmed.isEmpty {
            runSelfHealingWiFiScan()
            return
        }
        if automatic && trimmed.isEmpty, let s=saved, let savedURL=URL(string:s), savedURL.scheme?.lowercased() == "http" {
            launchWiFiPlan([CameraCandidate(url:savedURL,tcp:true,cache:max(200,min(1500,rtspCache)))],automatic:true,allowSelfHeal:true)
            return
        }
        let plan=SmartConnectPolicy.candidates(input:urlText,saved:saved,automatic:automatic,preferTCP:preferTCP,cache:rtspCache)
        guard !plan.isEmpty else{urlError=true;settings=true;return}
        autoHealingWiFi=false
        launchWiFiPlan(plan,automatic:automatic,allowSelfHeal:automatic)
    }
    private func startPhone(){guard canStart() else{return};autoHealingWiFi=false;discovery.cancel();stopCamera(preserveBackground:true);source = .phone;activeURL="";selected=true;userStartedCamera=true;resumeAfterBackground=nil;gps.start(background:companion.enabled || companion.hudActive || keepBackground);UIApplication.shared.isIdleTimerDisabled=true;camera.setEco(eco);if autoLog && !log.recording {log.start()};camera.start();log.event("camera_start",["source":"iPhone"])}
    private func releaseIdle(preserveBackground:Bool=false){
        if !preserveBackground && !companion.hudActive && !mapOnly {gps.stop()}
        else if preserveBackground {gps.setBackground(true)}
        UIApplication.shared.isIdleTimerDisabled=false
    }
    private func stopCamera(preserveBackground:Bool=false){
        if busy{log.event("camera_stop",["source":sourceName])}
        pitchMonitor.stop();kinematicEngine.reset();kinematicOutput=nil
        selected=false;rtsp.onExhausted=nil;camera.stop();rtsp.stop();releaseIdle(preserveBackground:preserveBackground)
        publishCompanion(force:true)
    }
    private func stopAll(){autoHealingWiFi=false;discovery.cancel();userStartedCamera=false;resumeAfterBackground=nil;stopCamera();companion.stop();gps.stop()}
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

private struct HondaSensingWordmark: View {
    let height: CGFloat
    var primary: Color = .white
    var accent: Color = sensingBlue

    var body: some View {
        Canvas { ctx, size in
            let s = size.height / 26.0
            let pt: (CGFloat, CGFloat) -> CGPoint = { CGPoint(x: $0 * s, y: $1 * s) }
            let style = StrokeStyle(lineWidth: 4.3 * s, lineCap: .square, lineJoin: .round)

            var lane = Path()
            // L
            lane.move(to: pt(4, 4))
            lane.addLine(to: pt(4, 19))
            lane.addQuadCurve(to: pt(8, 22), control: pt(4, 22))
            lane.addLine(to: pt(33, 22))
            // A
            lane.move(to: pt(43, 22))
            lane.addLine(to: pt(49, 6.5))
            lane.addQuadCurve(to: pt(53.5, 4), control: pt(50, 4))
            lane.addLine(to: pt(66.5, 4))
            lane.addQuadCurve(to: pt(71, 6.5), control: pt(70, 4))
            lane.addLine(to: pt(77, 22))
            lane.move(to: pt(46.5, 15))
            lane.addLine(to: pt(73.5, 15))
            // N
            lane.move(to: pt(88, 22))
            lane.addLine(to: pt(88, 4.5))
            lane.addLine(to: pt(119, 21.5))
            lane.addLine(to: pt(119, 4))
            // E
            lane.move(to: pt(160, 4))
            lane.addLine(to: pt(134, 4))
            lane.addQuadCurve(to: pt(130.5, 7), control: pt(130.5, 4))
            lane.addLine(to: pt(130.5, 19))
            lane.addQuadCurve(to: pt(134, 22), control: pt(130.5, 22))
            lane.addLine(to: pt(160, 22))
            lane.move(to: pt(130.5, 13))
            lane.addLine(to: pt(155, 13))

            var view = Path()
            // V
            view.move(to: pt(173, 4))
            view.addLine(to: pt(187.5, 22))
            view.addLine(to: pt(191.5, 22))
            view.addLine(to: pt(206, 4))
            // I
            view.move(to: pt(217, 4))
            view.addLine(to: pt(217, 22))
            // E
            view.move(to: pt(258, 4))
            view.addLine(to: pt(232, 4))
            view.addQuadCurve(to: pt(228.5, 7), control: pt(228.5, 4))
            view.addLine(to: pt(228.5, 19))
            view.addQuadCurve(to: pt(232, 22), control: pt(228.5, 22))
            view.addLine(to: pt(258, 22))
            view.move(to: pt(228.5, 13))
            view.addLine(to: pt(253, 13))
            // W
            view.move(to: pt(268, 4))
            view.addLine(to: pt(274, 22))
            view.addLine(to: pt(277.5, 22))
            view.addLine(to: pt(285, 9))
            view.addLine(to: pt(292.5, 22))
            view.addLine(to: pt(296, 22))
            view.addLine(to: pt(302, 4))

            ctx.stroke(lane, with: .color(primary), style: style)
            ctx.stroke(view, with: .color(accent), style: style)
        }
        .frame(width: height * (306.0 / 26.0), height: height)
        .accessibilityLabel("LaneView")
    }
}
