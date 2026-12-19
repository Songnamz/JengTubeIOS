import SwiftUI
import UIKit
import UserNotifications

@main
struct JengTubeApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    /// Unit tests run inside the app; it must not start loading anything then.
    private static let testing = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

    var body: some Scene {
        WindowGroup {
            if Self.testing {
                Color.black
            } else {
                Root()
            }
        }
    }
}

/// Redraws everything when the language changes.
private struct Root: View {
    @ObservedObject private var language = I18n.shared

    var body: some View {
        RootView()
            .id(language.choice)
            .preferredColorScheme(.dark)
            .tint(.white)
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    /// Which way up the app may be; the fullscreen button narrows it.
    static var orientations: UIInterfaceOrientationMask = .allButUpsideDown

    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        Uploads.register()
        return true
    }

    /// A notification about a new video was tapped.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard let id = response.notification.request.content.userInfo["videoId"] as? String else { return }
        await MainActor.run {
            let known = Uploads.shared.entries.first { $0.id == id }?.video
            PlayerController.shared.play(known ?? VideoItem(id: id, title: ""))
        }
    }

    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        Self.orientations
    }

    @MainActor
    static func setFullscreen(_ on: Bool) {
        orientations = on ? .landscape : .portrait
        if #available(iOS 16, *) {
            guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
            scene.keyWindow?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: on ? .landscapeRight : .portrait)) { _ in }
        } else {
            // iOS 15 turns the screen when asked this way.
            UIDevice.current.setValue((on ? UIInterfaceOrientation.landscapeRight : .portrait).rawValue, forKey: "orientation")
            UIViewController.attemptRotationToDeviceOrientation()
        }
        // Out of fullscreen: turning the phone works again a moment later.
        guard !on else { return }
        Task { @MainActor in
            try? await Task.sleep(seconds: 1)
            if orientations == .portrait { orientations = .allButUpsideDown }
        }
    }
}
