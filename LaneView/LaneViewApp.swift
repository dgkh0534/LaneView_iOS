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
                    else {cameraPanel(height:min(235,geo.size.width*0.57),frame:frame);adasPanel(height:165,frame:frame)}

                }.padding(.horizontal,16).padding(.top,8).padding(.bottom,12)}.scrollIndicators(.hidden)
            }
        }.background {ZStack {Color(red:0.035,green:0.065,blue:0.09);RadialGradient(colors:[mint.opacity(0.15),.clear],center:.topTrailing,startRadius:10,endRadius:370)}.ignoresSafeArea()}
        .safeAreaInset(edge:.bottom,spacing:0){controls.padding(.horizontal,16).padding(.vertical,9)}
        .sheet(isPresented:$settings){sourceSheet.presentationDetents([.medium,.large]).presentationDragIndicator(.visible)}
        .sheet(isPresented:$showInfo){NavigationStack {List {Section("Kiểm tra thực tế"){Text("Chỉ kiểm thử khi xe đỗ hoặc có hành khách thao tác. Camera sau iPhone chạy YOLOP cục bộ. JASSO chỉ xem RTSP. Không ghi hình, không gửi ảnh ra máy chủ.");Text("ADAS biểu diễn vị trí tương đối trong ảnh, không phải bản đồ mặt đường. Biên chưa đủ cặp được vẽ nét đứt; biểu tượng xe không xác định hướng. Khung camera chỉ hiển thị kết quả rất mới.");Text("Cự ly chưa được hiệu chuẩn. Dấu — nghĩa là không có số đo. Không dùng ứng dụng để quyết định phanh hoặc giữ khoảng cách.")};Section("Phiên bản"){Text("LaneView 4.4 · Native SwiftUI");Text("iOS 26 trở lên · Liquid Glass");Text("Không có CarPlay, WidgetKit hay video mẫu.")}}.navigationTitle("Thông tin").toolbar{ToolbarItem(placement:.confirmationAction){Button("Xong"){showInfo=false}}}}}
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
            if selected && source == .phone {CameraPreview(service:camera);if let f=frame,LivePolicy.fresh(f.captured,at:Date(),limit:0.35){CameraDetectionOverlay(frame:f).allowsHitTesting(false)}}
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
                func trace(_ points:[Point])->Path {var path=Path();for (i,q) in points.enumerated(){if i==0{path.move(to:p(q))}else{path.addLine(to:p(q))}};return path}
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
                    ctx.draw(Text(Image(systemName:"car.fill")).font(.system(size:12,weight:.medium)).foregroundColor(.white),at:center)
                }
            }
            if f.boxes.isEmpty && f.lanes==nil && f.partialLanes.isEmpty {Text("Chưa nhận diện được đối tượng").font(.caption).foregroundStyle(.secondary).frame(maxWidth:.infinity,maxHeight:.infinity)}
            else if f.lanes==nil {Text(f.partialLanes.isEmpty ? "Chưa thấy làn đường" : "Chưa đủ hai biên làn").font(.caption2).foregroundStyle(.secondary).padding(8).background(.black.opacity(0.65),in:Capsule()).padding(6)}
        } else {VStack(spacing:8){Image(systemName:"road.lanes").font(.system(size:32,weight:.light));Text(emptyMessage).font(.caption)}.foregroundStyle(.secondary).frame(maxWidth:.infinity,maxHeight:.infinity)}
    }}
}
