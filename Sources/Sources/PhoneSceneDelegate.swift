import UIKit

final class PhoneSceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        guard let windowScene = scene as? UIWindowScene else { return }
        let win = UIWindow(windowScene: windowScene)
        win.rootViewController = PhoneViewController()
        win.makeKeyAndVisible()
        self.window = win
    }

    func sceneDidDisconnect(_ scene: UIScene) {
        // User swiped the app closed from App Switcher -> dismiss Dynamic Island immediately
        TelemetryStore.shared.endAllLiveActivitiesForTermination()
    }
}
