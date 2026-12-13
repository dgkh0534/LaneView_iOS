import Foundation
struct Point: Equatable { var x: Double; var y: Double }
struct Detection: Equatable {
    var x1: Double; var y1: Double; var x2: Double; var y2: Double; var score: Double
    var center: Double { (x1+x2)/2 }
    var area: Double { max(0,x2-x1)*max(0,y2-y1) }
    func iou(_ b: Detection) -> Double {
        let a = max(0,min(x2,b.x2)-max(x1,b.x1))*max(0,min(y2,b.y2)-max(y1,b.y1))
        let u = area+b.area-a; return u > 0 ? a/u : 0
    }
}
struct Letterbox {
    let w: Int; let h: Int; let x: Int; let y: Int
    init(width: Int, height: Int, size: Int = 320) {
        let k = min(Double(size)/Double(max(1,width)),Double(size)/Double(max(1,height)))
        w = max(1,Int((Double(width)*k).rounded())); h = max(1,Int((Double(height)*k).rounded()))
        x = (size-w)/2; y = (size-h)/2
    }
    func normX(_ v: Double) -> Double { min(1,max(0,(v-Double(x))/Double(w))) }
    func normY(_ v: Double) -> Double { min(1,max(0,(v-Double(y))/Double(h))) }
}
struct LanePair: Equatable { var left: [Point]; var right: [Point] }
struct RoadGeometry {
    static func boxes(_ raw: [Float], box: Letterbox) -> [Detection] {
        guard raw.count % 6 == 0 else { return [] }
        var candidates: [Detection] = []
        for i in stride(from: 0,to: raw.count,by:6) {
            let v = raw[i..<i+6]; guard v.allSatisfy({$0.isFinite}),raw[i+2]>0,raw[i+3]>0 else {continue}
            let s = Double(raw[i+4]*raw[i+5]); guard s >= 0.32 else {continue}
            let cx=Double(raw[i]),cy=Double(raw[i+1]),w=Double(raw[i+2]),h=Double(raw[i+3])
            let d=Detection(x1:box.normX(cx-w/2),y1:box.normY(cy-h/2),x2:box.normX(cx+w/2),y2:box.normY(cy+h/2),score:s)
            if d.x2-d.x1>=0.012 && d.y2-d.y1>=0.018 { candidates.append(d) }
        }
        var kept:[Detection]=[]
        for d in candidates.sorted(by:{$0.score>$1.score}).prefix(160) { if !kept.contains(where:{$0.iou(d)>0.45}) { kept.append(d) }; if kept.count==32 {break} }
        return kept
    }
    // Conservative image-space estimate, not a ground-plane model or validated lane tracker.
    static func lanes(_ raw:[Float], box:Letterbox, size:Int=320)->LanePair? {
        guard raw.count == size*size*2,box.x>=0,box.y>=0,box.x+box.w<=size,box.y+box.h<=size else{return nil}
        let n=size*size
        var l:[Point]=[],r:[Point]=[]
        for step in (0...17).reversed() {
            let ny=0.40+Double(step)*0.03, y=min(size-1,box.y+Int(ny*Double(box.h)))
            var runs:[Double]=[]; var start:Int?
            for x in box.x...box.x+box.w {
                let active=x<box.x+box.w && raw[n+y*size+x].isFinite && raw[y*size+x].isFinite && raw[n+y*size+x]>raw[y*size+x]
                if active {if start==nil {start=x}} else if let a=start {if x-a<=max(2,Int(Double(box.w)*0.085)){runs.append(box.normX(Double(a+x-1)/2))};start=nil}
            }
            let candidates=runs.flatMap{a in runs.filter{$0-a>=0.065 && $0-a<=0.88}.map{(a,$0)}}
            let pair:(Double,Double)?
            if let pl=l.last,let pr=r.last {
                let d=max(1,(pl.y-ny)/0.03), limit=min(0.18,0.055*d)
                let tl=l.count>1 ? pl.x+(pl.x-l[l.count-2].x)*min(d,2):pl.x
                let tr=r.count>1 ? pr.x+(pr.x-r[r.count-2].x)*min(d,2):pr.x
                pair=candidates.filter{abs($0.0-pl.x)<=limit && abs($0.1-pr.x)<=limit && $0.1-$0.0<=pr.x-pl.x+0.09}.min{abs($0.0-tl)+abs($0.1-tr)<abs($1.0-tl)+abs($1.1-tr)}
            }else {
                guard ny>=0.76 else{break}
                pair=candidates.filter{$0.0<0.47 && $0.1>0.53 && $0.1-$0.0>=0.12}.min{($0.1-$0.0)<($1.1-$1.0)}
            }
            guard let pair=pair else{continue}
            l.append(Point(x:pair.0,y:ny));r.append(Point(x:pair.1,y:ny))
        }
        l.reverse();r.reverse()
        guard l.count>=6,let first=l.first,let last=l.last,last.y-first.y>=0.18,last.y>=0.78,let rf=r.first,let rl=r.last,rl.x-last.x>(rf.x-first.x)*1.03 else{return nil}
        return LanePair(left:l,right:r)
    }
    // Partial image-space traces only. Never extrapolate or declare an ego lane.
    static func partialTraces(_ raw:[Float], box:Letterbox, size:Int=320)->[[Point]] {
        guard raw.count == size*size*2, box.x >= 0, box.y >= 0,
              box.x+box.w <= size, box.y+box.h <= size else {return []}
        let n=size*size
        var rows:[[Double]]=[]
        for step in 0...17 {
            let ny=0.40+Double(step)*0.03, y=min(size-1,box.y+Int(ny*Double(box.h)))
            var runs:[Double]=[]; var start:Int?=nil
            for x in box.x...min(size,box.x+box.w) {
                let active=x<box.x+box.w && raw[n+y*size+x].isFinite && raw[y*size+x].isFinite && raw[n+y*size+x]>raw[y*size+x]
                if active {if start==nil {start=x}}
                else if let a=start {if x-a<=max(2,Int(Double(box.w)*0.085)) {runs.append(box.normX(Double(a+x-1)/2))};start=nil}
            }
            rows.append(runs)
        }
        var output:[[Point]]=[]
        for left in [true,false] {
            var run:[Point]=[]
            func finish(){if run.count>=5 {output.append(run)};run=[]}
            for (step,values) in rows.enumerated() {
                let candidates=values.filter{left ? $0<0.47 : $0>0.53}
                let target=run.last?.x ?? 0.5
                guard let x=candidates.min(by:{abs($0-target)<abs($1-target)}) else {finish();continue}
                if let last=run.last,abs(x-last.x)>0.12 {finish()}
                run.append(Point(x:x,y:0.40+Double(step)*0.03))
            }
            finish()
        }
        return output
    }
    static func threshold(_ speed:Double)->Double? { guard speed.isFinite,speed>=60,speed<=120 else{return nil};return speed==60 ? 35 : speed<=80 ? 55 : speed<=100 ? 70 : 100 }
    static func validRTSP(_ input:String)->URL? { let text=input.trimmingCharacters(in:.whitespacesAndNewlines); guard let c=URLComponents(string:text),c.scheme?.lowercased()=="rtsp",let host=c.host,!host.isEmpty,c.port.map({(1...65535).contains($0)}) ?? true else{return nil};return c.url }
}

// Shared freshness and connection policy; independent of the UI and Apple SDK.
enum LivePolicy {
    static func fresh(_ captured: Date, at now: Date, limit: TimeInterval) -> Bool {
        let age = now.timeIntervalSince(captured)
        return age >= 0 && age < limit
    }
    static func timedOut(start: Date, lastPlaying: Date?, at now: Date) -> Bool {
        now.timeIntervalSince(lastPlaying ?? start) >= 15
    }
}

// Platform-independent power budget. No work queued when critical.
enum PowerBudget {
    static func interval(eco:Bool,thermal:Int,millis:Double,network:Bool)->Double? {
        guard thermal<3 else{return nil}
        let base=network ? (eco ? 0.65:0.45):(eco ? 0.30:0.20)
        let floor=thermal==2 ? 1.0:thermal==1 ? 0.50:base
        return max(base,floor,max(0,millis)/1000*(eco ? 2.5:1.8))
    }
}
extension Detection {
    func blended(with old:Detection, alpha:Double)->Detection {
        func mix(_ a:Double,_ b:Double)->Double{a*alpha+b*(1-alpha)}
        return Detection(x1:mix(x1,old.x1),y1:mix(y1,old.y1),x2:mix(x2,old.x2),y2:mix(y2,old.y2),score:score)
    }
}
extension RoadGeometry {
    static func x(at y:Double,on trace:[Point])->Double? {
        guard let first=trace.first,let last=trace.last,y>=first.y,y<=last.y else{return nil}
        for (a,b) in zip(trace,trace.dropFirst()) where y>=a.y && y<=b.y && b.y>a.y {return a.x+(b.x-a.x)*(y-a.y)/(b.y-a.y)}
        return nil
    }
    static func smooth(_ current:[Point],old:[Point])->[Point] {
        current.map{p in guard let x=x(at:p.y,on:old),abs(x-p.x)<0.09 else{return p};return Point(x:0.70*p.x+0.30*x,y:p.y)}
    }
    static func nearlyStraight(_ pair:LanePair)->Bool {
        guard let a=pair.left.first,let b=pair.left.last,b.y-a.y>0.18,let r0=x(at:a.y,on:pair.right),let r1=x(at:b.y,on:pair.right) else{return false}
        let c0=(a.x+r0)/2,c1=(b.x+r1)/2
        return pair.left.allSatisfy{p in guard let r=x(at:p.y,on:pair.right) else{return false};return abs((p.x+r)/2-(c0+(c1-c0)*(p.y-a.y)/(b.y-a.y)))<0.035}
    }
}
// Matched detections are smoothed; missing observations are never invented/held.
struct ObservationFilter {
    private var previous:[Detection]=[]
    private var lane:LanePair?
    mutating func reset(){previous=[];lane=nil}
    mutating func apply(boxes:[Detection],lanes:LanePair?)->([Detection],LanePair?) {
        var matched=Set<Int>(), visible:[Detection]=[], next:[Detection]=[]
        for b in boxes.sorted(by:{$0.score>$1.score}) {
            let best=previous.indices.filter{!matched.contains($0) && b.iou(previous[$0])>0.25}.max{b.iou(previous[$0])<b.iou(previous[$1])}
            if let i=best {matched.insert(i);let d=b.blended(with:previous[i],alpha:0.78);visible.append(d);next.append(d)}
            else {next.append(b);if b.score>=0.55 {visible.append(b)}}
        }
        previous=next
        var out=lanes
        if let l=lanes,let old=lane {out=LanePair(left:RoadGeometry.smooth(l.left,old:old.left),right:RoadGeometry.smooth(l.right,old:old.right))}
        lane=out
        return (visible,out)
    }
}

struct GroundMark:Codable,Equatable {let x:Double;let y:Double;let metres:Double}
struct RangeProfile:Codable,Equatable {
    let marks:[GroundMark];let setback:Double;let aspect:Double;let orientation:Int
    let horizon:Double;let scale:Double;let residual:Double
    var validation:RangeValidation? = nil
    static func fit(_ marks:[GroundMark],setback:Double,aspect:Double,orientation:Int)->RangeProfile? {
        let m=marks.sorted{$0.metres<$1.metres}
        guard m.count==3, setback.isFinite,(0...4.6).contains(setback),aspect.isFinite,aspect>0,
              m.allSatisfy({$0.x.isFinite && $0.y.isFinite && $0.metres.isFinite && (0.15...0.85).contains($0.x) && (0.05...0.97).contains($0.y) && (2...150).contains($0.metres)}),
              m[1].metres-m[0].metres>=2,m[2].metres-m[1].metres>=2,m[2].metres-m[0].metres>=8,
              m[0].y-m[1].y>=0.015,m[1].y-m[2].y>=0.015,m[0].y-m[2].y>=0.08 else{return nil}
        let inv0=1/(m[0].metres+setback),inv2=1/(m[2].metres+setback)
        let k=(m[0].y-m[2].y)/(inv0-inv2),h=m[0].y-k*inv0
        guard k>0,h.isFinite,h>=(-0.5),h<m[2].y-0.015 else{return nil}
        let predicted=k/(m[1].y-h)-setback,err=abs(predicted-m[1].metres)
        let midX=m[2].x+(m[0].x-m[2].x)*(m[1].y-m[2].y)/(m[0].y-m[2].y)
        guard err<=max(0.75,0.12*m[1].metres),abs(midX-m[1].x)<0.045 else{return nil}
        return RangeProfile(marks:m,setback:setback,aspect:aspect,orientation:orientation,horizon:h,scale:k,residual:err)
    }
    func estimate(y:Double,x:Double,aspect:Double,orientation:Int)->Double? {
        guard marks.count==3,aspect.isFinite,abs(aspect/self.aspect-1)<0.025,orientation==self.orientation,
              y.isFinite,x.isFinite,y>=marks[2].y,y<=marks[0].y,y-horizon>=0.015 else{return nil}
        let center=marks[2].x+(marks[0].x-marks[2].x)*(y-marks[2].y)/(marks[0].y-marks[2].y)
        guard abs(x-center)<0.085 else{return nil}
        let d=scale/(y-horizon)-setback
        guard d.isFinite,d>=marks[0].metres-0.001,d<=marks[2].metres+0.001 else{return nil}
        return d
    }
    func lead(boxes:[Detection],lane:LanePair?,aspect:Double,orientation:Int)->Double? {
        guard let lane=lane,RoadGeometry.nearlyStraight(lane) else{return nil}
        return boxes.compactMap{b->Double? in
            guard b.score>=0.50,b.y2<0.97,b.x1>0.01,b.x2<0.99,
                  let l=RoadGeometry.x(at:b.y2,on:lane.left),let r=RoadGeometry.x(at:b.y2,on:lane.right),r-l>0.08,
                  b.center>l+(r-l)*0.12,b.center<r-(r-l)*0.12 else{return nil}
            return estimate(y:b.y2,x:b.center,aspect:aspect,orientation:orientation)
        }.min()
    }
}

// Bounded, explicit-host RTSP discovery. No subnet scan or credential guessing.
struct CameraCandidate: Equatable {
    let url:URL
    let tcp:Bool
    let cache:Int
    var transport:String {tcp ? "TCP" : "UDP"}
}
enum SmartConnectPolicy {
    static let initialTimeout:TimeInterval=15
    static let lossTimeout:TimeInterval=15
    static let maximumRecoveries=2
    static func canPersist(_ url:URL)->Bool {url.user==nil && url.password==nil && url.query==nil && url.fragment==nil}
    static func candidates(input:String, saved:String?, automatic:Bool, preferTCP:Bool=true, cache:Int=350)->[CameraCandidate] {
        let text=input.trimmingCharacters(in:.whitespacesAndNewlines)
        guard automatic || !text.isEmpty else{return []}
        let base=RoadGeometry.validRTSP(text.isEmpty ? "rtsp://192.168.1.1:554/" : text)
        guard let base=base else{return []}
        let boundedCache=max(200,min(cache,1500))
        var urls=[base]
        if automatic,canPersist(base),let c=URLComponents(url:base,resolvingAgainstBaseURL:false) {
            if let saved=saved,let u=RoadGeometry.validRTSP(saved),u.host?.lowercased()==base.host?.lowercased(),(u.port ?? 554)==(base.port ?? 554),canPersist(u) {urls.insert(u,at:0)}
            for path in ["/","/live","/stream"] {var copy=c;copy.path=path;copy.query=nil;copy.fragment=nil;if let u=copy.url{urls.append(u)}}
        }
        var unique=[URL]();for u in urls where !unique.contains(u){unique.append(u)}
        let transports=automatic ? [preferTCP,!preferTCP]:[preferTCP]
        return unique.prefix(4).flatMap{u in transports.map{CameraCandidate(url:u,tcp:$0,cache:boundedCache)}}
    }
    static func recovery(_ candidate:CameraCandidate,attempt:Int)->CameraCandidate? {
        guard (1...maximumRecoveries).contains(attempt) else{return nil}
        return CameraCandidate(url:candidate.url,tcp:attempt==1 ? candidate.tcp:!candidate.tcp,cache:min(1500,candidate.cache+attempt*200))
    }
    static func backoff(_ attempt:Int)->TimeInterval {Double(min(4,max(1,attempt)*2))}
    static func timedOut(lastEvidence:Date?,start:Date,now:Date)->Bool {now.timeIntervalSince(lastEvidence ?? start)>=lossTimeout}
}

// Only flag stalled decoding when the decoder has actually exposed a positive counter.
struct DecodeProgress {
    private var lastCount:Int?
    private var lastAdvance:Date?
    mutating func observe(_ count:Int,now:Date){
        guard count>0 else{lastCount=nil;lastAdvance=nil;return}
        if lastCount != count {lastCount=count;lastAdvance=now}
    }
    func stalled(at now:Date)->Bool {lastAdvance.map{now.timeIntervalSince($0)>=15} ?? false}
}
