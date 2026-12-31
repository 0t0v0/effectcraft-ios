import SwiftUI
import UIKit

final class EffectCraftAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        .landscape
    }
}

@main
struct EffectCraftApp: App {
    @UIApplicationDelegateAdaptor(EffectCraftAppDelegate.self) private var appDelegate
    @StateObject private var engine = EffectCraftEngine()

    var body: some Scene {
        WindowGroup {
            Group {
                if engine.isStudioOpen {
                    StudioView()
                } else {
                    ProjectsHomeView()
                }
            }
            .environmentObject(engine)
            .environment(\.layoutDirection, .rightToLeft)
            .preferredColorScheme(.dark)
            .statusBarHidden(true)
            .onOpenURL { url in
                Task {
                    await engine.handleIncomingURL(url)
                }
            }
        }
    }
}
