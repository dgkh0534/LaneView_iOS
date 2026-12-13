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
            let s = Double(raw[i+4]*raw[i+5]); guard s >= 0.36 else {continue}
            let cx=Double(raw[i]),cy=Double(raw[i+1]),w=Double(raw[i+2]),h=Double(raw[i+3])
            let d=Detection(x1:box.normX(cx-w/2),y1:box.normY(cy-h/2),x2:box.normX(cx+w/2),y2:box.normY(cy+h/2),score:s)
            if d.x2-d.x1>=0.019 && d.y2-d.y1>=0.028 { candidates.append(d) }
        }
        var kept:[Detection]=[]
        for d in candidates.sorted(by:{$0.score>$1.score}).prefix(160) { if !kept.contains(where:{$0.iou(d)>0.45}) { kept.append(d) }; if kept.count==32 {break} }
        return kept
    }
    // Conservative image-space estimate, not a ground-plane model or validated lane tracker.
    static func lanes(_ raw:[Float], box:Letterbox, size:Int=320)->LanePair? {
        guard raw.count == size*size*2 else {return nil}; let n=size*size
        var l:[Point]=[],r:[Point]=[]
        for step in 0...15 {
            let ny=0.48+Double(step)*0.03, y=min(size-1,box.y+Int(ny*Double(box.h)))
            var runs:[Double]=[]; var start:Int?=nil
            for x in box.x...min(size,box.x+box.w) {
                let active=x<min(size,box.x+box.w) && raw[n+y*size+x].isFinite && raw[y*size+x].isFinite && raw[n+y*size+x]>raw[y*size+x]
                if active {if start==nil {start=x}} else if let a=start {if x-a<=max(2,Int(Double(box.w)*0.085)) {runs.append(box.normX(Double(a+x-1)/2))};start=nil}
            }
            guard let left=runs.filter({$0<0.47}).max(),let right=runs.filter({$0>0.53}).min(),right-left>=0.10,right-left<=0.88 else {continue}
            if let pl=l.last,let pr=r.last,abs(pl.x-left)>0.15 || abs(pr.x-right)>0.15 {continue}
            l.append(Point(x:left,y:ny));r.append(Point(x:right,y:ny))
        }
        guard l.count>=7,let first=l.first,let last=l.last,last.y-first.y>=0.24,last.y>=0.78,let rf=r.first,let rl=r.last,rl.x-last.x>(rf.x-first.x)*1.05 else {return nil}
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
