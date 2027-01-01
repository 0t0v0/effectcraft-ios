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
    @Environment(\.scenePhase) private var scenePhase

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
            .onChange(of: scenePhase) { _, newPhase in
                if newPhase == .inactive || newPhase == .background {
                    Task {
                        await engine.flushAutoSaveForBackground()
                    }
                }
            }
        }
    }
}
