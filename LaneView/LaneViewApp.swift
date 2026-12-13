import SwiftUI
import UIKit
import AVFoundation

private let mint=Color(red:0.65,green:0.92,blue:0.82)
@main struct LaneViewApp:App {var body:some Scene {WindowGroup {Dashboard().preferredColorScheme(.dark)}}}
struct Dashboard:View {
    enum Source:String {case phone, wifi}
    @StateObject private var gps=SpeedService()
    @StateObject private var camera=CameraService()
    @StateObject private var rtsp=RTSPService()
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var source:Source = .phone
    @State private var selected=false
    @State private var settings=false
    @State private var showInfo=false
    @State private var urlText=""
    @State private var urlError=false
    private var active:Bool {source == .phone ? camera.running:rtsp.playing}
    private var status:String {source == .phone ? camera.status:rtsp.status}
    private var connecting:Bool {source == .phone ? camera.opening : rtsp.active && !rtsp.playing}
    private var busy:Bool {active || connecting}
    private var sourceName:String {source == .phone ? "iPhone" : "JASSO"}
    var body:some View {
        GeometryReader { geo in
            let landscape=geo.size.width>geo.size.height
            TimelineView(.periodic(from:.now,by:0.25)){ tick in
                let frame=source == .phone && camera.running ? camera.frame.flatMap{LivePolicy.fresh($0.captured,at:tick.date,limit:1.5) ? $0:nil}:nil
                ScrollView { VStack(alignment:.leading,spacing:14){
                    header
                    if landscape { HStack(alignment:.top,spacing:12){cameraPanel(height: max(150,geo.size.height-170),frame:frame);adasPanel(height:max(110,geo.size.height-240),frame:frame)} }
                    else {cameraPanel(height:min(235,geo.size.width*0.57),frame:frame);adasPanel(height:132,frame:frame)}

                }.padding(.horizontal,16).padding(.top,8).padding(.bottom,12)}.scrollIndicators(.hidden)
            }
        }.background {ZStack {Color(red:0.035,green:0.065,blue:0.09);RadialGradient(colors:[mint.opacity(0.15),.clear],center:.topTrailing,startRadius:10,endRadius:370)}.ignoresSafeArea()}
        .safeAreaInset(edge:.bottom,spacing:0){controls.padding(.horizontal,16).padding(.vertical,9)}
        .sheet(isPresented:$settings){sourceSheet.presentationDetents([.medium,.large]).presentationDragIndicator(.visible)}
        .sheet(isPresented:$showInfo){NavigationStack {List {Section("Kiểm tra thực tế"){Text("Chỉ kiểm thử khi xe đỗ hoặc có hành khách thao tác. Camera sau iPhone chạy YOLOP cục bộ. JASSO chỉ xem RTSP. Không ghi hình, không gửi ảnh ra máy chủ.");Text("Cự ly chưa được hiệu chuẩn. Dấu — nghĩa là không có số đo. Không dùng ứng dụng để quyết định phanh hoặc giữ khoảng cách.")};Section("Phiên bản"){Text("LaneView 4.3 · Native SwiftUI");Text("iOS 26 trở lên · Liquid Glass");Text("Không có CarPlay, WidgetKit hay video mẫu.")}}.navigationTitle("Thông tin").toolbar{ToolbarItem(placement:.confirmationAction){Button("Xong"){showInfo=false}}}}}
        .onChange(of:phase){_,p in if p == .background {stopAll()} }
        .onChange(of:camera.opening){_,opening in if !opening && !camera.running && source == .phone {releaseIdle()}}
        .onChange(of:camera.running){_,running in if !running && !camera.opening && source == .phone {releaseIdle()}}
        .onChange(of:rtsp.active){_,active in if !active && source == .wifi {releaseIdle()}}
        .onDisappear{stopAll()}
    }
    private var header:some View {HStack(spacing:11){Image(systemName:"road.lanes").font(.title2.weight(.semibold)).foregroundStyle(mint).frame(width:46,height:46).glassEffect(.regular,in:.rect(cornerRadius:15));VStack(alignment:.leading,spacing:2){Text("LaneView").font(.system(.title2,design:.default,weight:.semibold));Text(sourceName).font(.caption).foregroundStyle(.secondary)};Spacer();Button{showInfo=true}label:{Image(systemName:"info").font(.headline).frame(width:28,height:28)}.buttonStyle(.glass).accessibilityLabel("Thông tin")}}
    private func cameraPanel(height:CGFloat,frame:RoadFrame?)->some View {VStack(alignment:.leading,spacing:10){
        HStack{Label("Camera",systemImage:"video").font(.headline);Spacer();HStack(spacing:5){Circle().fill(active ? mint:Color.gray).frame(width:7,height:7);Text(active ? "Trực tiếp" : connecting ? "Đang mở" : "Tắt").font(.caption2.weight(.semibold)).tracking(0.7)}.padding(.horizontal,10).padding(.vertical,6).glassEffect(.regular,in:.capsule)}
        ZStack {Color.black
            if selected && source == .phone {CameraPreview(service:camera)}
            else if selected && source == .wifi {RTSPPreview(service:rtsp)}
            if !active {VStack(spacing:10){if connecting {ProgressView().tint(mint)} else {Image(systemName:"video.slash").font(.system(size:32,weight:.light))};Text(selected ? status : "Camera đang tắt").font(.subheadline).multilineTextAlignment(.center).padding(.horizontal,8);if selected && source == .phone && !connecting && AVCaptureDevice.authorizationStatus(for:.video) == .denied {Button("Cấp quyền camera"){if let u=URL(string:UIApplication.openSettingsURLString){UIApplication.shared.open(u)}}.buttonStyle(.glass)}}.foregroundStyle(.secondary)}
        }.frame(height:height).clipShape(RoundedRectangle(cornerRadius:19))
    }.padding(13).frame(maxWidth:.infinity,alignment:.leading).background(.white.opacity(0.055),in:RoundedRectangle(cornerRadius:26)).overlay{RoundedRectangle(cornerRadius:26).strokeBorder(.white.opacity(0.09),lineWidth:1)}}
    private func adasPanel(height:CGFloat,frame:RoadFrame?)->some View {VStack(alignment:.leading,spacing:10){
        HStack{Label("ADAS",systemImage:"sensor").font(.headline);Spacer();Image(systemName:frame != nil ? "circle.fill":"circle").foregroundStyle(frame != nil ? mint:Color.secondary).accessibilityLabel(frame != nil ? "Có kết quả nhận diện" : "Chưa có kết quả nhận diện")}
        RoadView(frame:frame,emptyMessage:source == .wifi ? "Chưa hỗ trợ ADAS qua Wi-Fi" : active && camera.aiFailed ? "Nhận diện chưa khả dụng" : active ? "Đang chờ nhận diện" : "Chờ camera").frame(height:height).clipShape(RoundedRectangle(cornerRadius:18))
        HStack(spacing:8){metric("Tốc độ",gps.kmh.map{String(Int($0.rounded()))} ?? "—","km/h");metric("Cự ly","—","m").accessibilityHint("Chưa có số đo cự ly thực")}
    }.padding(13).frame(maxWidth:.infinity,alignment:.leading).background(.white.opacity(0.055),in:RoundedRectangle(cornerRadius:26)).overlay{RoundedRectangle(cornerRadius:26).strokeBorder(.white.opacity(0.09),lineWidth:1)}}
    private func metric(_ title:String,_ value:String,_ unit:String)->some View {VStack(alignment:.leading,spacing:4){Text(title).font(.caption2).foregroundStyle(.secondary).lineLimit(2);Text(value).font(.system(.title2,design:.rounded,weight:.semibold)).monospacedDigit().contentTransition(.numericText()).minimumScaleFactor(0.55).lineLimit(1).animation(reduceMotion ? nil:.easeInOut(duration:0.18),value:value);if !unit.isEmpty {Text(unit).font(.caption2).foregroundStyle(.secondary)}}.frame(maxWidth:.infinity,alignment:.leading).padding(9).background(.white.opacity(0.055),in:RoundedRectangle(cornerRadius:13))}
    private var controls:some View {GlassEffectContainer(spacing:12){HStack(spacing:12){Button{settings=true}label:{Label("Nguồn camera",systemImage:"wifi").font(.subheadline.weight(.semibold)).frame(maxWidth:.infinity).padding(.vertical,7)}.buttonStyle(.glass);Button{if busy{stopAll()}else if source == .phone{startPhone()}else if let url=RoadGeometry.validRTSP(urlText){startWiFi(url)}else{settings=true}}label:{Label(busy ? "Dừng":"Mở camera",systemImage:busy ? "stop.fill":"video.fill").font(.subheadline.weight(.semibold)).frame(maxWidth:.infinity).padding(.vertical,7)}.buttonStyle(.glassProminent).tint(mint).foregroundStyle(.black)}}}
    private var sourceSheet:some View {NavigationStack{Form{Section("Nguồn trực tiếp"){Button{startPhone();settings=false}label:{Label("Camera sau iPhone",systemImage:"iphone")};Text("Kết nối Wi-Fi JASSO trong Cài đặt iOS trước. Nhập URL RTSP đầy đủ đã xác minh.").font(.footnote).foregroundStyle(.secondary);TextField("rtsp://…",text:$urlText).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL);if urlError{Text("URL RTSP không hợp lệ.").foregroundStyle(.red).font(.footnote)};Button{guard let url=RoadGeometry.validRTSP(urlText) else {urlError=true;return};urlError=false;startWiFi(url);settings=false}label:{Label("Kết nối JASSO",systemImage:"wifi")};Button("Mở Cài đặt iPhone"){if let u=URL(string:UIApplication.openSettingsURLString){UIApplication.shared.open(u)}}};Section("GPS"){Text(gps.detail).font(.footnote)}}.navigationTitle("Nguồn camera").toolbar{ToolbarItem(placement:.confirmationAction){Button("Xong"){settings=false}}}}}
    private func startWiFi(_ url:URL){stopAll();source = .wifi;selected=true;gps.start();UIApplication.shared.isIdleTimerDisabled=true;rtsp.start(url)}
    private func startPhone(){stopAll();source = .phone;selected=true;gps.start();UIApplication.shared.isIdleTimerDisabled=true;camera.start()}
    private func releaseIdle(){gps.stop();UIApplication.shared.isIdleTimerDisabled=false}
    private func stopAll(){selected=false;camera.stop();rtsp.stop();gps.stop();UIApplication.shared.isIdleTimerDisabled=false}
}
struct RoadView:View {
    let frame:RoadFrame?
    let emptyMessage:String
    var body:some View { ZStack {Color.black.opacity(0.55);if let f=frame {Canvas {ctx,size in
        let w=size.width,h=size.height
        // Display in original normalized image coordinates. No fake vehicle heading or metric distance.
        let iw=min(w,h*CGFloat(f.aspect)),ih=iw/CGFloat(f.aspect),ox=(w-iw)/2,oy=(h-ih)/2
        func p(_ point:Point)->CGPoint{CGPoint(x:ox+point.x*iw,y:oy+point.y*ih)}
        if let lane=f.lanes {var fill=Path();if let first=lane.left.first{fill.move(to:p(first));for q in lane.left.dropFirst(){fill.addLine(to:p(q))};for q in lane.right.reversed(){fill.addLine(to:p(q))};fill.closeSubpath();ctx.fill(fill,with:.color(mint.opacity(0.13)))};for points in [lane.left,lane.right]{var line=Path();for (i,q) in points.enumerated(){if i==0{line.move(to:p(q))}else{line.addLine(to:p(q))}};ctx.stroke(line,with:.color(mint),style:StrokeStyle(lineWidth:2,lineCap:.round,lineJoin:.round))}}
        for b in f.boxes {let rect=CGRect(x:ox+b.x1*iw,y:oy+b.y1*ih,width:(b.x2-b.x1)*iw,height:(b.y2-b.y1)*ih);ctx.stroke(Path(roundedRect:rect,cornerRadius:3),with:.color(.white.opacity(0.85)),lineWidth:1.5)}
    };if f.boxes.isEmpty && f.lanes==nil {Text("Chưa nhận diện được đối tượng").font(.caption).foregroundStyle(.secondary)}}else{VStack(spacing:8){Image(systemName:"road.lanes").font(.system(size:32,weight:.light));Text(emptyMessage).font(.caption)}.foregroundStyle(.secondary)}} }
}
