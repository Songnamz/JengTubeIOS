import SwiftUI
import UIKit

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
    @State private var language = I18n.shared

    var body: some View {
        RootView()
            .id(language.choice)
            .preferredColorScheme(.dark)
            .tint(.white)
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    /// Which way up the app may be; the fullscreen button narrows it.
    static var orientations: UIInterfaceOrientationMask = .allButUpsideDown

    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        Self.orientations
    }

    @MainActor
    static func setFullscreen(_ on: Bool) {
        orientations = on ? .landscape : .portrait
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
        scene.keyWindow?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: on ? .landscapeRight : .portrait)) { _ in }
        // Out of fullscreen: turning the phone works again a moment later.
        guard !on else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1))
            if orientations == .portrait { orientations = .allButUpsideDown }
        }
    }
}
