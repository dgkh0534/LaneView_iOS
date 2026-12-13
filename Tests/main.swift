import Foundation
func check(_ condition:@autoclosure()->Bool,_ label:String){if !condition(){fatalError("FAIL: \(label)")};print("PASS: \(label)")}
let wide=Letterbox(width:1280,height:720);check(wide.w==320 && wide.h==180 && wide.y==70,"landscape letterbox")
let tall=Letterbox(width:720,height:1280);check(tall.h==320 && tall.w==180 && tall.x==70,"portrait letterbox")
check(RoadGeometry.boxes([160,160,64,50,0.9,0.9,161,160,64,50,0.8,0.9,40,140,40,40,0.1,0.9],box:wide).count==1,"NMS and confidence")
check(RoadGeometry.boxes([.nan,1,2,3,1,1],box:wide).isEmpty,"invalid prediction")
check(RoadGeometry.lanes([Float](repeating:0,count:204800),box:wide)==nil,"no phantom lane")
var mask=[Float](repeating:0,count:204800)
for y in 0..<wide.h {let u=Double(y)/Double(wide.h),left=Int(160-100*u),right=Int(160+100*u);for x in [left,right]{for dx in -1...1 {mask[102400+(y+wide.y)*320+x+dx]=1}}}
check(RoadGeometry.lanes(mask,box:wide) != nil,"synthetic perspective lane")
check(RoadGeometry.lanes([1,2],box:wide)==nil,"invalid lane shape")
check(RoadGeometry.validRTSP("rtsp://192.168.1.1:554/live") != nil,"RTSP valid URL")
check(RoadGeometry.validRTSP("https://192.168.1.1") == nil,"reject HTTP")
check(RoadGeometry.validRTSP("rtsp://") == nil,"reject absent host")
check(RoadGeometry.threshold(60)==35 && RoadGeometry.threshold(80)==55 && RoadGeometry.threshold(81)==70 && RoadGeometry.threshold(101)==100 && RoadGeometry.threshold(59)==nil,"reference boundaries (not displayed live)")

let t=Date(timeIntervalSince1970:1000)
check(LivePolicy.fresh(t,at:t.addingTimeInterval(1.49),limit:1.5),"fresh camera result")
check(!LivePolicy.fresh(t,at:t.addingTimeInterval(1.5),limit:1.5),"stale camera result hidden")
check(!LivePolicy.fresh(t,at:t.addingTimeInterval(-0.1),limit:1.5),"future result rejected")
check(!LivePolicy.fresh(t,at:t.addingTimeInterval(2),limit:2),"stale GPS hidden")
check(!LivePolicy.timedOut(start:t,lastPlaying:nil,at:t.addingTimeInterval(14)),"RTSP connection grace")
check(LivePolicy.timedOut(start:t,lastPlaying:nil,at:t.addingTimeInterval(15)),"RTSP initial timeout")
check(!LivePolicy.timedOut(start:t,lastPlaying:t.addingTimeInterval(300),at:t.addingTimeInterval(310)),"RTSP reconnect grace after long playback")
check(LivePolicy.timedOut(start:t,lastPlaying:t.addingTimeInterval(300),at:t.addingTimeInterval(315)),"RTSP loss timeout")

check(RoadGeometry.partialTraces([Float](repeating:0,count:204800),box:wide).isEmpty,"no partial traces on empty mask")
var oneSide=[Float](repeating:0,count:204800)
for y in 0..<wide.h {let x=Int(140-70*Double(y)/Double(wide.h));for dx in -1...1{oneSide[102400+(y+wide.y)*320+x+dx]=1}}
check(RoadGeometry.lanes(oneSide,box:wide)==nil,"single boundary not promoted to lane pair")
check(RoadGeometry.partialTraces(oneSide,box:wide).count==1,"one observed boundary retained")
check(RoadGeometry.partialTraces([1,2],box:wide).isEmpty,"partial invalid shape")
var shortMask=[Float](repeating:0,count:204800)
for y in 0..<10 {shortMask[102400+(wide.y+90+y)*320+100]=1}
check(RoadGeometry.partialTraces(shortMask,box:wide).isEmpty,"short noise rejected")
