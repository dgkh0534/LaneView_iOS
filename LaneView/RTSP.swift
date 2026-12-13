import SwiftUI
import MobileVLCKit

// RTSP preview only: never pass a preview image or synthetic result to ADAS.
final class RTSPService:ObservableObject {
    let player=VLCMediaPlayer()
    @Published var active=false
    @Published private(set) var playing=false
    @Published var status="Chưa kết nối"
    private var timer:Timer?
    private var started=Date()
    private var lastPlaying:Date?
    func start(_ url:URL){stop();started=Date();lastPlaying=nil;active=true;status="Đang kết nối RTSP…";let media=VLCMedia(url:url);media.addOptions(["rtsp-tcp":true,"network-caching":300,"no-audio":true]);player.media=media;player.play()
        timer=Timer.scheduledTimer(withTimeInterval:0.5,repeats:true){[weak self] _ in guard let self=self,self.active else{return};self.playing=self.player.isPlaying;if self.playing {self.lastPlaying=Date();self.status="Camera JASSO"}else if LivePolicy.timedOut(start:self.started,lastPlaying:self.lastPlaying,at:Date()) {self.stop();self.status="Không nhận được luồng · kiểm tra URL/Wi-Fi"}else{self.status="Đang kết nối RTSP…"}}
    }
    func stop(){timer?.invalidate();timer=nil;player.stop();player.media=nil;active=false;playing=false;status="RTSP đã dừng"}
}
struct RTSPPreview:UIViewRepresentable {
    let service:RTSPService
    func makeUIView(context:Context)->UIView{let v=UIView();v.backgroundColor = .black;service.player.drawable=v;return v}
    func updateUIView(_ uiView:UIView,context:Context){}
}
