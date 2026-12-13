import SwiftUI
import Combine
import UIKit
import AVFoundation

private let mint=Color(red:0.65,green:0.92,blue:0.82)
@main struct LaneViewApp:App {var body:some Scene {WindowGroup {Dashboard().preferredColorScheme(.dark)}}}
struct Dashboard:View {
    enum Source:String {case phone, wifi}
    @StateObject private var gps=SpeedService()
    @StateObject private var camera=CameraService()
    @StateObject private var rtsp=RTSPService()
    @StateObject private var log=TripLog()
    @StateObject private var companion=Companion()
    @AppStorage("laneview.adasOnly") private var adasOnly=true
    @State private var lastBackend="Chờ AI"
    private let companionTimer=Timer.publish(every:0.5,on:.main,in:.common).autoconnect()
    @AppStorage("laneview.eco") private var eco=true
    @State private var urlText=UserDefaults.standard.string(forKey:"laneview.lastRTSP") ?? ""
    @AppStorage("laneview.experimentalWarning") private var experimentalWarning=false
    @State private var diagnosticImage:URL?
    @State private var profiles:[String:RangeProfile] = (try? JSONDecoder().decode([String:RangeProfile].self,from:UserDefaults.standard.data(forKey:"laneview.rangeProfiles") ?? Data())) ?? [:]
    @State private var thermalAlert=false
    @State private var activeURL=""
    private var profileKey:String {cameraProfileKey(source:source.rawValue,url:source == .wifi ? (rtsp.confirmedURL?.absoluteString ?? "") : activeURL)}
    private var latestFrame:RoadFrame? {source == .phone ? (camera.running ? camera.frame:nil):(rtsp.playing ? rtsp.frame:nil)}
    private var freshFrame:RoadFrame? {latestFrame.flatMap{LivePolicy.fresh($0.captured,at:Date(),limit:1.5) ? $0:nil}}
    private func reading(_ f:RoadFrame?)->RangeReading? {
        guard let f=f,LivePolicy.fresh(f.captured,at:Date(),limit:1.5),source == .phone || rtsp.confirmedURL != nil,let p=profiles[profileKey] else{return nil}
        return p.reading(boxes:f.boxes,lane:f.lanes,aspect:f.aspect,orientation:f.orientation)
    }
    private func estimated(_ f:RoadFrame?)->Double? {reading(f)?.metres}
    private var reference:Double? {guard let speed=gps.kmh else{return nil};return RoadGeometry.threshold(speed)}
    private func publishCompanion(){
        guard companion.enabled else{return}
        let frame=freshFrame, r=reading(frame)
        let ref=reference
        let state=LaneActivity.ContentState(distance:r.map{Int($0.metres.rounded())},margin:r.map{Int(ceil($0.margin))},speed:gps.kmh.map{Int($0.rounded())},reference:ref.map{Int($0)},caution:r.map{v in ref.map{v.lower<$0} ?? false} ?? false,source:sourceName,captured:r==nil ? nil:frame?.captured)
        companion.publish(state)
    }
    private func saveProfile(_ p:RangeProfile){profiles[profileKey]=p;persistProfiles();log.event("calibration_saved",["source":sourceName,"check_error_m":p.residual,"min_m":p.marks[0].metres,"max_m":p.marks[2].metres])}
    private func persistProfiles(){if let d=try? JSONEncoder().encode(profiles){UserDefaults.standard.set(d,forKey:"laneview.rangeProfiles")}}
    private func recordFrame(){if let f=freshFrame {if lastBackend != f.backend {lastBackend=f.backend;log.event("ai_backend",["backend":f.backend])};log.observation(f,source:sourceName,speed:gps.kmh,range:estimated(f))};publishCompanion()}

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
        GeometryReader { geo in
            let landscape=geo.size.width>geo.size.height
            TimelineView(.periodic(from:.now,by:0.5)){ tick in
                let frame=latestFrame.flatMap{LivePolicy.fresh($0.captured,at:Date(),limit:1.5) ? $0:nil}
                ScrollView { VStack(alignment:.leading,spacing:14){
                    header
                    HStack {Button {adasOnly.toggle()} label:{Label(adasOnly ? "Camera" : "ADAS",systemImage:adasOnly ? "video" : "car.front")}.buttonStyle(.glass);Spacer();Button {if companion.enabled {companion.stop()} else {companion.start();publishCompanion()}} label:{Label(companion.enabled ? "Tắt Live" : "Bật Live",systemImage:"rectangle.connected.to.line.below").font(.caption.weight(.semibold))}.buttonStyle(.glass).disabled(!busy && !companion.enabled)}
                    Text(companion.message).font(.caption2).foregroundStyle(.secondary)
                    if adasOnly {
                        adasPanel(height:max(180,min(340,geo.size.height*0.46)),frame:frame)
                        if selected && source == .wifi {RTSPPreview(service:rtsp).frame(height:72).clipShape(RoundedRectangle(cornerRadius:12)).accessibilityLabel("Camera JASSO")}
                        if selected && source == .phone {CameraPreview(service:camera).frame(height:72).clipShape(RoundedRectangle(cornerRadius:12))}
                    }
                    else if landscape { HStack(alignment:.top,spacing:12){cameraPanel(height: max(150,geo.size.height-170),frame:frame);adasPanel(height:max(110,geo.size.height-240),frame:frame)} }
                    else {cameraPanel(height:min(260,geo.size.width*0.67),frame:frame);adasPanel(height:190,frame:frame)}

                }.padding(.horizontal,16).padding(.top,8).padding(.bottom,12)}.scrollIndicators(.hidden)
            }
        }.background {ZStack {Color(red:0.035,green:0.065,blue:0.09);RadialGradient(colors:[mint.opacity(0.15),.clear],center:.topTrailing,startRadius:10,endRadius:370)}.ignoresSafeArea()}
        .safeAreaInset(edge:.bottom,spacing:0){controls.padding(.horizontal,16).padding(.vertical,9)}
        .sheet(isPresented:$settings){sourceSheet.presentationDetents([.medium,.large]).presentationDragIndicator(.visible)}
        .sheet(isPresented:$showInfo){infoSheet}
        .alert("iPhone quá nóng",isPresented:$thermalAlert){Button("OK",role:.cancel){}}message:{Text("Camera và AI đã dừng. Để iPhone nguội rồi mở lại khi xe đỗ.")}
        .onReceive(NotificationCenter.default.publisher(for:ProcessInfo.thermalStateDidChangeNotification).receive(on:RunLoop.main)){_ in
            let state=ProcessInfo.processInfo.thermalState
            log.event("thermal",["state":state.rawValue]);if state == .critical && busy {stopAll();thermalAlert=true}
        }
        .onAppear{companion.clearOrphans()}
        .onReceive(companionTimer){_ in publishCompanion()}
        .onChange(of:eco){_,v in camera.setEco(v);rtsp.setEco(v)}
        .onChange(of:camera.frame?.captured){_,_ in recordFrame()}
        .onChange(of:rtsp.frame?.captured){_,_ in recordFrame()}
        .onChange(of:camera.aiStatus){_,v in if source == .phone {log.event("ai_status",["source":"iPhone","state":v])}}
        .onChange(of:rtsp.aiStatus){_,v in if source == .wifi {log.event("ai_status",["source":"JASSO","state":v])}}
        .onChange(of:rtsp.status){_,v in if source == .wifi {log.event("camera_status",["source":"JASSO","state":v])}}
        .onChange(of:camera.status){_,v in if source == .phone {log.event("camera_status",["source":"iPhone","state":v])}}
        .onChange(of:phase){_,p in if p == .background {stopAll();log.stop()} }
        .onChange(of:camera.opening){_,opening in if !opening && !camera.running && source == .phone {releaseIdle()}}
        .onChange(of:camera.running){_,running in if !running && !camera.opening && source == .phone {releaseIdle()}}
        .onChange(of:rtsp.active){_,active in if !active && source == .wifi && !rtsp.active {releaseIdle()}}
        .onDisappear{stopAll()}
    }
    private var header:some View {HStack(spacing:11){Image("BrandIcon").resizable().scaledToFit().frame(width:46,height:46).clipShape(RoundedRectangle(cornerRadius:13));VStack(alignment:.leading,spacing:2){Text("LaneView").font(.system(.title2,design:.default,weight:.semibold));Text(sourceName).font(.caption).foregroundStyle(.secondary)};Spacer();Button{showInfo=true}label:{Image(systemName:"info").font(.headline).frame(width:28,height:28)}.buttonStyle(.glass).accessibilityLabel("Thông tin")}}
    private func cameraPanel(height:CGFloat,frame:RoadFrame?)->some View {VStack(alignment:.leading,spacing:10){
        HStack{Label("Camera",systemImage:"video").font(.headline);Spacer();HStack(spacing:5){Circle().fill(active ? mint:Color.gray).frame(width:7,height:7);Text(active ? (source == .wifi && rtsp.confirmedURL == nil && !viewOnly ? "Đang kiểm tra" : "Trực tiếp") : connecting ? "Đang mở" : "Tắt").font(.caption2.weight(.semibold)).tracking(0.7)}.padding(.horizontal,10).padding(.vertical,6).glassEffect(.regular,in:.capsule)}
        ZStack {Color.black
            if selected && source == .phone {CameraPreview(service:camera);if let f=frame,LivePolicy.fresh(f.captured,at:Date(),limit:0.35){CameraDetectionOverlay(frame:f).allowsHitTesting(false)}}
            else if selected && source == .wifi {RTSPPreview(service:rtsp)}
            if !active {VStack(spacing:10){if connecting {ProgressView().tint(mint)} else {Image(systemName:"video.slash").font(.system(size:32,weight:.light))};Text(selected ? status : "Camera đang tắt").font(.subheadline).multilineTextAlignment(.center).padding(.horizontal,8);if selected && source == .phone && !connecting && AVCaptureDevice.authorizationStatus(for:.video) == .denied {Button("Cấp quyền camera"){if let u=URL(string:UIApplication.openSettingsURLString){UIApplication.shared.open(u)}}.buttonStyle(.glass)}}.foregroundStyle(.secondary)}
        }.frame(height:height).clipShape(RoundedRectangle(cornerRadius:19))
    }.padding(13).frame(maxWidth:.infinity,alignment:.leading).background(.white.opacity(0.055),in:RoundedRectangle(cornerRadius:26)).overlay{RoundedRectangle(cornerRadius:26).strokeBorder(.white.opacity(0.09),lineWidth:1)}}
    private func adasPanel(height:CGFloat,frame:RoadFrame?)->some View {VStack(alignment:.leading,spacing:10){
        HStack{Label("ADAS",systemImage:"sensor").font(.headline);Spacer();if ProcessInfo.processInfo.thermalState == .serious {Label("Giảm tải",systemImage:"thermometer.medium").font(.caption2).foregroundStyle(.orange)};Image(systemName:frame != nil ? "circle.fill":"circle").foregroundStyle(frame != nil ? mint:Color.secondary).accessibilityLabel(frame != nil ? "Có kết quả nhận diện" : "Chưa có kết quả nhận diện")}
        RoadView(frame:frame,emptyMessage:!active ? "Chờ camera" : source == .wifi ? rtsp.aiStatus : camera.aiFailed ? "Nhận diện chưa khả dụng" : "Đang chờ nhận diện").frame(height:height).clipShape(RoundedRectangle(cornerRadius:18))
        HStack(spacing:8){metric("Tốc độ",gps.kmh.map{String(Int($0.rounded()))} ?? "—","km/h");metric("Cự ly ước tính",estimated(frame).map{String(Int($0.rounded()))} ?? "—","m").accessibilityHint("Chỉ hiện khi có hiệu chuẩn và kết quả đủ điều kiện")}
        HStack{metric("Ngưỡng tham chiếu",reference.map{String(Int($0))} ?? "—","m");metric("Biên kiểm tra",reading(frame).map{ "±\(Int(ceil($0.margin)))" } ?? "—","m")}
        if let r=reading(frame),let threshold=reference,r.lower<threshold {Label("Nên tăng cự ly · số đo tham khảo",systemImage:"exclamationmark.triangle").font(.caption.weight(.semibold)).foregroundStyle(.orange)}
        if reading(frame)==nil {Text("Chưa có cự ly đủ điều kiện · kiểm tra hiệu chuẩn 6 mốc").font(.caption).foregroundStyle(.secondary)}
        Text(frame?.backend ?? "AI đang chờ").font(.caption2).foregroundStyle(.secondary)
        Text("Biên kiểm tra không phải sai số bảo đảm; không dùng để quyết định phanh.").font(.caption2).foregroundStyle(.secondary)
    }.padding(13).frame(maxWidth:.infinity,alignment:.leading).background(.white.opacity(0.055),in:RoundedRectangle(cornerRadius:26)).overlay{RoundedRectangle(cornerRadius:26).strokeBorder(.white.opacity(0.09),lineWidth:1)}}
    private func metric(_ title:String,_ value:String,_ unit:String)->some View {VStack(alignment:.leading,spacing:4){Text(title).font(.caption2).foregroundStyle(.secondary).lineLimit(2);Text(value).font(.system(.title2,design:.rounded,weight:.semibold)).monospacedDigit().contentTransition(.numericText()).minimumScaleFactor(0.55).lineLimit(1).animation(reduceMotion ? nil:.easeInOut(duration:0.18),value:value);if !unit.isEmpty {Text(unit).font(.caption2).foregroundStyle(.secondary)}}.frame(maxWidth:.infinity,alignment:.leading).padding(9).background(.white.opacity(0.055),in:RoundedRectangle(cornerRadius:13))}
    private var controls:some View {GlassEffectContainer(spacing:12){HStack(spacing:12){Button{settings=true}label:{Label("Nguồn camera",systemImage:"wifi").font(.subheadline.weight(.semibold)).frame(maxWidth:.infinity).padding(.vertical,7)}.buttonStyle(.glass);Button{if busy{stopAll();if autoLog{log.stop()}}else if source == .phone{startPhone()}else {startWiFi(automatic:lastAutomatic)}}label:{Label(busy ? "Dừng":"Mở camera",systemImage:busy ? "stop.fill":"video.fill").font(.subheadline.weight(.semibold)).frame(maxWidth:.infinity).padding(.vertical,7)}.buttonStyle(.glassProminent).tint(mint).foregroundStyle(.black)}}}
    private var sourceSheet:some View {NavigationStack{Form{
        Section("Nguồn trực tiếp"){
            Button{startPhone();settings=false}label:{Label("Camera sau iPhone",systemImage:"iphone")}
            Text("Kết nối Wi-Fi của JASSO trong Cài đặt iOS và cho phép Mạng cục bộ. Có thể để trống URL để thử địa chỉ dự kiến 192.168.1.1:554. Chỉ thao tác khi xe đỗ.").font(.footnote).foregroundStyle(.secondary)
            TextField("rtsp://192.168.1.1:554/…",text:$urlText).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
            if urlError{Text("URL RTSP không hợp lệ. Dùng rtsp://địa-chỉ:port/đường-dẫn.").foregroundStyle(.red).font(.footnote)}
            Button{startWiFi(automatic:true)}label:{Label("Tự động kết nối JASSO",systemImage:"wifi")}
            Button{startWiFi(automatic:false)}label:{Label("Kết nối URL đã nhập",systemImage:"link")}
            Button("Mở Cài đặt iPhone"){if let u=URL(string:UIApplication.openSettingsURLString){UIApplication.shared.open(u)}}
        }
        Section("Kết nối nâng cao"){
            Toggle("Ưu tiên TCP",isOn:$preferTCP)
            Toggle("Tự kết nối lại",isOn:$autoRecovery)
            Toggle("Chỉ xem video",isOn:$viewOnly)
            Picker("Bộ đệm",selection:$rtspCache){Text("350 ms · Thấp").tag(350);Text("700 ms · Ổn định").tag(700);Text("1.200 ms · Mạng yếu").tag(1200)}
            Text("Tự động thử URL đã lưu, URL nhập, /, /live, /stream trên cùng địa chỉ và cổng. Không dò mạng, không thử mật khẩu. Chỉ xem video giúp chẩn đoán khi AI không lấy được ảnh.").font(.caption).foregroundStyle(.secondary)
        }
        Section("Hiệu năng"){Toggle("Ưu tiên mát máy",isOn:$eco);Toggle("Ghi nhật ký khi mở camera",isOn:$autoLog);Text("Giảm tần suất AI khi máy nóng; luồng camera vẫn độc lập. Nhật ký lưu trên máy, không lưu video.").font(.caption).foregroundStyle(.secondary)}
    }.navigationTitle("Nguồn camera").toolbar{ToolbarItem(placement:.confirmationAction){Button("Xong"){settings=false}}}}}
    private var infoSheet:some View {NavigationStack {List {
        Section {VStack(spacing:9){Image("BrandIcon").resizable().scaledToFit().frame(width:76,height:76).clipShape(RoundedRectangle(cornerRadius:20));Text("LaneView").font(.title2.weight(.semibold));Text("5.1 · CarPlay Companion").font(.caption).foregroundStyle(.secondary);Text("Tác giả: dgkh05").font(.caption2).foregroundStyle(.secondary)}.frame(maxWidth:.infinity).padding(.vertical,8)}
        Section("Giới thiệu"){Text("LaneView là ứng dụng thử nghiệm thị giác máy tính hỗ trợ quan sát làn đường và phương tiện, sử dụng camera iPhone hoặc camera hành trình qua Wi-Fi. AI hoạt động cục bộ trên thiết bị.").font(.subheadline);Text("Không thay thế quan sát của người lái, Honda SENSING hoặc hệ thống an toàn được chứng nhận. Chỉ thao tác khi xe đỗ.").font(.footnote).foregroundStyle(.secondary)}
        Section("CarPlay Companion"){Text("Dùng Waze trên màn hình xe, giữ LaneView mở trên iPhone. Live Activity không bảo đảm cập nhật thời gian thực; chỉ dùng khi xe đỗ để kiểm tra.");Text(companion.message).font(.caption);Text(lastBackend).font(.caption)}
        Section("Hiệu năng"){Toggle("Ưu tiên mát máy",isOn:$eco);Text("\(ProcessInfo.processInfo.thermalState == .nominal ? "Nhiệt độ bình thường" : ProcessInfo.processInfo.thermalState == .fair ? "Máy đang ấm" : "Đang giới hạn tải")").font(.caption).foregroundStyle(.secondary)}
        Section("Honda City RS · Hiệu chuẩn"){
            if let f=freshFrame, (gps.kmh ?? 0)<1 {let key=profileKey;NavigationLink{CalibrationView(sample:f,onSave:{p in guard key==profileKey else{return};saveProfile(p)})}label:{Label("Hiệu chuẩn từ ảnh hiện tại",systemImage:"scope")}}
            else {Text("Mở camera, đỗ xe và chờ ảnh AI để hiệu chuẩn.").font(.footnote).foregroundStyle(.secondary)}
            if let p=profiles[profileKey] {Text(String(format:"Phạm vi %.1f–%.1f m · sai số mốc giữa %.2f m",p.marks[0].metres,p.marks[2].metres,p.residual)).font(.caption);Text(p.validation == nil ? "Hồ sơ cũ · cần hiệu chuẩn lại 6 mốc" : "Đã kiểm tra mốc đất · chưa kiểm định xe thật").font(.caption);Button("Xóa hiệu chuẩn nguồn này",role:.destructive){profiles.removeValue(forKey:profileKey);persistProfiles()}}
            Toggle("Cảnh báo thử nghiệm",isOn:$experimentalWarning).disabled((gps.kmh ?? 0)>1);Text("Chỉ bật khi kiểm thử có hành khách. Không dùng cảnh báo để quyết định phanh.").font(.caption).foregroundStyle(.secondary);Text("Kích thước xe tham khảo 4,589 m × 1,748 m × 1,467 m (City RS bản 2023). Đo vị trí lắp camera thực tế; không suy ra từ chiều dài xe.").font(.footnote).foregroundStyle(.secondary)
        }
        Section("Nhật ký kiểm thử"){
            Button{if log.recording {log.stop()}else{log.start();log.event("camera_status",["source":sourceName,"state":status])}}label:{Label(log.recording ? "Dừng và lưu nhật ký":"Bắt đầu ghi nhật ký",systemImage:log.recording ? "stop.circle":"record.circle")}
            Text(log.message).font(.caption).foregroundStyle(.secondary)
            if let url=log.latest,!log.recording {ShareLink(item:url){Label("Xuất nhật ký gần nhất",systemImage:"square.and.arrow.up")}}
            if let f=freshFrame {Button{saveDiagnosticImage(f)}label:{Label("Lưu ảnh thử nghiệm hiện tại",systemImage:"camera")}}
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
        urlError=false;lastAutomatic=automatic;stopAll();source = .wifi;activeURL="";selected=true;settings=false;gps.start();UIApplication.shared.isIdleTimerDisabled=true;rtsp.setEco(eco)
        rtsp.onDiagnostic={ [weak log] event,values in log?.event(event,values) }
        if autoLog && !log.recording {log.start()}
        log.event("camera_start",["source":"JASSO","automatic":automatic,"candidates":plan.count,"view_only":viewOnly]);rtsp.start(plan,viewOnly:viewOnly,autoRecovery:autoRecovery)
    }
    private func startPhone(){guard canStart() else{return};stopAll();source = .phone;activeURL="";selected=true;gps.start();UIApplication.shared.isIdleTimerDisabled=true;camera.setEco(eco);if autoLog && !log.recording {log.start()};camera.start();log.event("camera_start",["source":"iPhone"])}
    private func releaseIdle(){companion.stop();gps.stop();UIApplication.shared.isIdleTimerDisabled=false}
    private func stopAll(){companion.stop();if busy{log.event("camera_stop",["source":sourceName])};selected=false;camera.stop();rtsp.stop();gps.stop();UIApplication.shared.isIdleTimerDisabled=false}
}
// Camera overlay uses exactly the same aspect-fit geometry as the preview.
struct CameraDetectionOverlay:View {
    let frame:RoadFrame
    var body:some View {Canvas {ctx,size in
        guard frame.aspect.isFinite,frame.aspect>0 else{return}
        let iw=min(size.width,size.height*CGFloat(frame.aspect)),ih=iw/CGFloat(frame.aspect)
        let ox=(size.width-iw)/2,oy=(size.height-ih)/2
        for b in frame.boxes {
            let r=CGRect(x:ox+b.x1*iw,y:oy+b.y1*ih,width:(b.x2-b.x1)*iw,height:(b.y2-b.y1)*ih)
            ctx.stroke(Path(roundedRect:r,cornerRadius:3),with:.color(mint),lineWidth:1.5)
        }
    }.accessibilityHidden(true)}
}
struct RoadView:View {
    let frame:RoadFrame?
    let emptyMessage:String
    var body:some View {ZStack(alignment:.topLeading) {
        Color.black.opacity(0.55)
        if let f=frame {
            Canvas {ctx,size in
                // Image-space schematic: use available panel area, not the camera aspect ratio.
                // No metric depth, direction or fabricated lane lines.
                let pad:CGFloat=14
                let w=max(1,size.width-pad*2),h=max(1,size.height-pad*2)
                func p(_ q:Point)->CGPoint {CGPoint(x:pad+q.x*w,y:pad+q.y*h)}
                func trace(_ points:[Point])->Path {
                    var path=Path();guard let first=points.first else{return path};path.move(to:p(first))
                    if points.count>2 {for i in 1..<(points.count-1) {let a=p(points[i]),b=p(points[i+1]);path.addQuadCurve(to:CGPoint(x:(a.x+b.x)/2,y:(a.y+b.y)/2),control:a)}}
                    if let last=points.last {path.addLine(to:p(last))};return path
                }
                if let lane=f.lanes {
                    var area=Path();let points=lane.left+Array(lane.right.reversed())
                    for (i,q) in points.enumerated(){if i==0{area.move(to:p(q))}else{area.addLine(to:p(q))}};area.closeSubpath()
                    ctx.fill(area,with:.color(mint.opacity(0.12)))
                    for points in [lane.left,lane.right] {ctx.stroke(trace(points),with:.color(mint),style:StrokeStyle(lineWidth:2.3,lineCap:.round,lineJoin:.round))}
                } else {
                    for points in f.partialLanes {ctx.stroke(trace(points),with:.color(mint.opacity(0.75)),style:StrokeStyle(lineWidth:2,lineCap:.round,lineJoin:.round,dash:[5,4]))}
                }
                // Mark detected vehicles only; marker size is for legibility, not real dimensions.
                for b in f.boxes.sorted(by:{$0.y2<$1.y2}) {
                    let center=p(Point(x:b.center,y:(b.y1+b.y2)/2))
                    let width=max(20,min(35,CGFloat(b.x2-b.x1)*w))
                    let r=CGRect(x:center.x-width/2,y:center.y-10,width:width,height:20)
                    ctx.fill(Path(roundedRect:r,cornerRadius:6),with:.color(Color(red:0.12,green:0.20,blue:0.24)))
                    ctx.stroke(Path(roundedRect:r,cornerRadius:6),with:.color(.white.opacity(0.8)),lineWidth:0.8)
                    ctx.draw(Text(Image(systemName:"car.fill")).font(.system(size:14,weight:.medium)).foregroundColor(.white),at:center)
                }
            }
            if f.boxes.isEmpty && f.lanes==nil && f.partialLanes.isEmpty {Text("Chưa nhận diện được đối tượng").font(.caption).foregroundStyle(.secondary).frame(maxWidth:.infinity,maxHeight:.infinity)}
            else if f.lanes==nil {Text(f.partialLanes.isEmpty ? "Chưa thấy làn đường" : "Chưa đủ hai biên làn").font(.caption2).foregroundStyle(.secondary).padding(8).background(.black.opacity(0.65),in:Capsule()).padding(6)}
        } else {VStack(spacing:8){Image(systemName:"road.lanes").font(.system(size:32,weight:.light));Text(emptyMessage).font(.caption)}.foregroundStyle(.secondary).frame(maxWidth:.infinity,maxHeight:.infinity)}
    }}
}
