import ActivityKit
import Foundation
import Combine

@MainActor final class Companion: ObservableObject {
    @Published private(set) var message="Chưa bật Live Activity"
    @Published private(set) var enabled=false
    private var activity: Activity<LaneActivity>?
    private var lastUpdate=Date.distantPast
    private var worker:Task<Void,Never>?
    private var lastWasValid=false
    private var pending:LaneActivity.ContentState?
    private var generation=0
    func start() {
        guard !enabled, ActivityAuthorizationInfo().areActivitiesEnabled else {message="Live Activities chưa được cấp quyền hoặc đang bật";return}
        let empty=LaneActivity.ContentState(caution:false,source:"LaneView")
        do {
            activity=try Activity.request(attributes:LaneActivity(name:"LaneView"),content:ActivityContent(state:empty,staleDate:Date()),pushType:nil)
            enabled=true;lastWasValid=false;message="Live Activity đã bật · chờ dữ liệu";lastUpdate = .distantPast
        } catch {message="Không mở được Live Activity: \(error.localizedDescription)"}
    }
    func publish(_ state:LaneActivity.ContentState) {
        guard enabled, let a=activity else{return}
        let now=Date()
        let invalid=state.distance==nil
        guard invalid != !lastWasValid || now.timeIntervalSince(lastUpdate)>=1 else{return}
        lastWasValid = !invalid;lastUpdate=now;pending=state
        guard worker==nil else{return}
        let token=generation
        worker=Task { [weak self] in
            guard let self=self else{return}
            while !Task.isCancelled,self.generation==token,let next=self.pending {
                self.pending=nil
                let expiry=next.captured.map{$0.addingTimeInterval(1.5)} ?? Date()
                await a.update(ActivityContent(state:next,staleDate:expiry))
            }
            if self.generation==token {self.worker=nil}
        }
    }
    func stop() {
        generation+=1;pending=nil;worker?.cancel();worker=nil;enabled=false;message="Live Activity đã tắt"
        guard let a=activity else{return};activity=nil
        let empty=LaneActivity.ContentState(caution:false,source:"Đã dừng")
        Task {await a.end(ActivityContent(state:empty,staleDate:Date()),dismissalPolicy:.immediate)}
    }
    func clearOrphans() {for a in Activity<LaneActivity>.activities where a.id != activity?.id {Task {await a.end(nil,dismissalPolicy:.immediate)}}}
}
