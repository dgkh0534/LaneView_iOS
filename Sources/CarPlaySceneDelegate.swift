import UIKit
import CarPlay

final class CarPlayViewController: UIViewController {
    private let widgetView = SpeedWidgetView()

    override func loadView() {
        view = widgetView
    }
}

final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate {
    private var interfaceController: CPInterfaceController?
    private var carWindow: CPWindow?

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didConnect interfaceController: CPInterfaceController,
        to window: CPWindow
    ) {
        self.interfaceController = interfaceController
        self.carWindow = window

        UrbanGpsEngine.shared.start()

        window.rootViewController = CarPlayViewController()
        window.isHidden = false

        let template = CPMapTemplate()
        template.automaticallyHidesNavigationBar = true
        template.hidesButtonsWithNavigationBar = true
        template.leadingNavigationBarButtons = []
        template.trailingNavigationBarButtons = []

        interfaceController.setRootTemplate(template, animated: false, completion: nil)
    }

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didDisconnect interfaceController: CPInterfaceController,
        from window: CPWindow
    ) {
        window.rootViewController = nil
        self.carWindow = nil
        self.interfaceController = nil
    }
}
