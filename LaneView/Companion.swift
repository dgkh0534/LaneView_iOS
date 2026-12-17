import ActivityKit
import Foundation
import Combine

@MainActor final class Companion: ObservableObject {
    @Published private(set) var message = "Chưa bật HUD"
    @Published private(set) var hudActive = false
    @Published private(set) var enabled = false
    @Published private(set) var permissionDenied = false
    private var activity: Activity<LaneActivity>?
    private var lastUpdate = Date.distantPast
    private var worker: Task<Void, Never>?
    private var observer: Task<Void, Never>?
    private var lastState: LaneActivity.ContentState?
    private var pending: LaneActivity.ContentState?
    private var generation = 0
    var onEnded: (() -> Void)?

    func startHUD() {
        hudActive = true
        startLiveActivity()
    }

    @discardableResult
    func retryLiveActivityIfNeeded() -> Bool {
        guard hudActive, !enabled else { return enabled }
        startLiveActivity()
        return enabled
    }

    private func startLiveActivity() {
        guard !enabled else { return }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            permissionDenied = true
            message = "Live Activities đang tắt — HUD chỉ chạy trong ứng dụng"
            return
        }
        permissionDenied = false
        clearOrphans()
        do {
            let initial = LaneActivity.ContentState.gps(nil, captured: nil, statusNote: "Đang chờ GPS")
            let a = try Activity.request(
                attributes: LaneActivity(name: "LaneView"),
                content: ActivityContent(state: initial, staleDate: Date()),
                pushType: nil
            )
            activity = a
            enabled = true
            message = "Live Activity đang bật"
            lastUpdate = .distantPast
            lastState = nil
            observer = Task { [weak self] in
                for await state in a.activityStateUpdates {
                    guard let self = self, !Task.isCancelled, self.activity?.id == a.id else { return }
                    if state == .ended || state == .dismissed {
                        self.finish(endActivity: false)
                        return
                    }
                }
            }
        } catch {
            message = "Không bật được Live Activity: \(error.localizedDescription)"
        }
    }

    func publish(_ state: LaneActivity.ContentState, force: Bool = false) {
        guard enabled, let a = activity else { return }
        let now = Date()
        let info = ProcessInfo.processInfo
        let changedValidity = (state.distance == nil) != (lastState?.distance == nil)
            || (state.speed == nil) != (lastState?.speed == nil)
            || state.caution != lastState?.caution
            || (state.speed == nil && state.statusNote != lastState?.statusNote)
        guard HUDPolicy.shouldPublishActivity(
            elapsed: now.timeIntervalSince(lastUpdate),
            hasDistance: state.distance != nil,
            validityChanged: changedValidity,
            force: force,
            thermalRaw: info.thermalState.rawValue,
            lowPower: info.isLowPowerModeEnabled
        ) else { return }
        // Repeated empty states do not need updates; valid GPS fixes refresh staleDate.
        guard force || state != lastState else { return }
        lastState = state
        lastUpdate = now
        pending = state
        guard worker == nil else { return }
        let token = generation
        worker = Task { [weak self] in
            guard let self = self else { return }
            while !Task.isCancelled, self.generation == token, let next = self.pending {
                self.pending = nil
                await a.update(ActivityContent(state: next, staleDate: next.expiry))
            }
            if self.generation == token { self.worker = nil }
        }
    }

    func stop() { finish(endActivity: true) }

    private func finish(endActivity: Bool) {
        let wasActive = hudActive || activity != nil
        let a = activity
        generation += 1
        pending = nil
        lastState = nil
        worker?.cancel(); worker = nil
        observer?.cancel(); observer = nil
        activity = nil
        hudActive = false
        enabled = false
        permissionDenied = false
        message = "HUD đã tắt"
        if wasActive { onEnded?() }
        if endActivity, let a = a {
            Task {
                await a.end(
                    ActivityContent(state: .gps(nil, captured: nil, statusNote: "HUD đã tắt"), staleDate: Date()),
                    dismissalPolicy: .immediate
                )
            }
        }
    }

    func clearOrphans() {
        for a in Activity<LaneActivity>.activities where a.id != activity?.id {
            Task { await a.end(nil, dismissalPolicy: .immediate) }
        }
    }
}
