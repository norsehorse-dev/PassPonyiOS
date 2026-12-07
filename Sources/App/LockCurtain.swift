import SwiftUI
import UIKit

/// The lock screen in a window of its own, above everything the app can
/// present (3.0, #10).
///
/// The lock used to be an overlay on the store list. A sheet, an alert or
/// a file picker sits above that, so with Settings open the app could be
/// left and come back to, the prompt ignored, and Settings used without
/// ever unlocking. A window at a higher level covers all of them, takes
/// the touches, and takes the keyboard away from whatever had it.
@MainActor
enum LockCurtain {
    private static var windows: [ObjectIdentifier: UIWindow] = [:]

    static var isUp: Bool { !windows.isEmpty }

    /// Put `content` over every window the app has. Safe to call again:
    /// a scene that already has its curtain keeps it.
    static func raise<Content: View>(_ content: Content) {
        // Whatever was being typed into stops receiving keys.
        UIApplication.shared.sendAction(
            #selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil
        )
        for scene in UIApplication.shared.connectedScenes {
            guard let scene = scene as? UIWindowScene else { continue }
            let id = ObjectIdentifier(scene)
            if windows[id] != nil { continue }
            let window = UIWindow(windowScene: scene)
            window.windowLevel = .alert + 1
            window.backgroundColor = .systemBackground
            window.rootViewController = UIHostingController(rootView: content)
            window.isHidden = false
            window.makeKey()
            windows[id] = window
        }
    }

    static func lower() {
        guard !windows.isEmpty else { return }
        for window in windows.values {
            window.isHidden = true
            window.rootViewController = nil
        }
        windows.removeAll()
        // Hand the keyboard and key events back to the app's own window.
        for scene in UIApplication.shared.connectedScenes {
            guard let scene = scene as? UIWindowScene else { continue }
            scene.windows.first { $0.windowLevel == .normal && !$0.isHidden }?.makeKey()
        }
    }
}
