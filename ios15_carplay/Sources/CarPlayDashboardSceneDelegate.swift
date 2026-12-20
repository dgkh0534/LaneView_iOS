import UIKit
import CarPlay

final class CarPlayDashboardViewController: UIViewController {
    private let roadView: AdasRoadView = {
        let v = AdasRoadView()
        v.isCompactDashboard = true
        return v
    }()

    override func loadView() {
        view = roadView
    }
}

final class CarPlayDashboardSceneDelegate: UIResponder, CPTemplateApplicationDashboardSceneDelegate {
    private var dashboardWindow: UIWindow?

    func templateApplicationDashboardScene(
        _ templateApplicationDashboardScene: CPTemplateApplicationDashboardScene,
        didConnect dashboardController: CPDashboardController,
        to window: UIWindow
    ) {
        self.dashboardWindow = window
        window.rootViewController = CarPlayDashboardViewController()
        window.isHidden = false
        UrbanGpsEngine.shared.start()
    }

    func templateApplicationDashboardScene(
        _ templateApplicationDashboardScene: CPTemplateApplicationDashboardScene,
        didDisconnect dashboardController: CPDashboardController,
        from window: UIWindow
    ) {
        window.rootViewController = nil
        self.dashboardWindow = nil
    }
}
