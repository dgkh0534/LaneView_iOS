import Foundation

// Ground-mark checks are not proof of vehicle detection accuracy.
struct RangeValidation: Codable, Equatable {
    let checks: [GroundMark]
    let maxError: Double
}
struct RangeReading: Equatable {
    let metres: Double
    let margin: Double // illustrative conservative allowance, not a certified confidence interval
    var lower: Double { max(0, metres-margin) }
}
extension RangeProfile {
    func validated(with checks: [GroundMark]) -> RangeProfile? {
        guard marks.count == 3, checks.count == 3 else { return nil }
        let sorted=checks.sorted{$0.metres<$1.metres}
        let lo=marks[0].metres, hi=marks[2].metres, span=hi-lo
        guard span>0, sorted[0].metres < lo+span*0.4,
              sorted[1].metres >= lo+span*0.25, sorted[1].metres <= lo+span*0.75,
              sorted[2].metres > lo+span*0.6,
              sorted[1].metres-sorted[0].metres>=1, sorted[2].metres-sorted[1].metres>=1 else { return nil }
        var errors=[residual]
        for m in sorted {
            guard marks.allSatisfy({abs($0.metres-m.metres)>=0.5}),
                  let d=estimate(y:m.y,x:m.x,aspect:aspect,orientation:orientation),
                  abs(d-m.metres)<=max(0.75,0.08*m.metres) else {return nil}
            errors.append(abs(d-m.metres))
        }
        var result=self; result.validation=RangeValidation(checks:sorted,maxError:errors.max() ?? 0);return result
    }
    func reading(boxes:[Detection],lane:LanePair?,aspect:Double,orientation:Int)->RangeReading? {
        guard let validation=validation, validation.maxError.isFinite, validation.maxError>=0,
              let lane=lane,RoadGeometry.nearlyStraight(lane),aspect.isFinite,aspect>0 else{return nil}
        // A closer visible candidate may not have a valid ground-plane estimate.
        // Never silently substitute a farther vehicle.
        let possible=boxes.filter { b in
            guard b.score>=0.5 else{return false}
            guard let l=RoadGeometry.x(at:b.y2,on:lane.left),let r=RoadGeometry.x(at:b.y2,on:lane.right),r>l else{return true}
            return b.center>=l && b.center<=r
        }
        guard let closest=possible.max(by:{$0.y2<$1.y2}) else{return nil}
        let candidates=[closest].compactMap { b -> RangeReading? in
            guard b.score>=0.6,b.y2<0.97,b.x1>0.01,b.x2<0.99,
                  let l=RoadGeometry.x(at:b.y2,on:lane.left),let r=RoadGeometry.x(at:b.y2,on:lane.right),r-l>0.08,
                  b.center>l+(r-l)*0.18,b.center<r-(r-l)*0.18,
                  let d=estimate(y:b.y2,x:b.center,aspect:aspect,orientation:orientation) else{return nil}
            // Two model-input pixels: a sensitivity scenario, NOT a measured detector error.
            let dy=2.0/(320.0/min(max(aspect,1),10))
            guard let near=estimate(y:b.y2+dy,x:b.center,aspect:aspect,orientation:orientation),
                  let far=estimate(y:b.y2-dy,x:b.center,aspect:aspect,orientation:orientation) else{return nil}
            let margin=max(d-near,far-d)+validation.maxError
            guard margin.isFinite,margin<=max(2,0.25*d) else{return nil}
            return RangeReading(metres:d,margin:margin)
        }
        // Do not show a farther vehicle when a closer candidate failed the uncertainty gate.
        guard let best=candidates.min(by:{$0.metres<$1.metres}),
              let raw=lead(boxes:boxes,lane:lane,aspect:aspect,orientation:orientation),abs(best.metres-raw)<0.01 else{return nil}
        return best
    }
}
