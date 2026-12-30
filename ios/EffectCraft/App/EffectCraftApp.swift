import SwiftUI

@main
struct EffectCraftApp: App {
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
            .preferredColorScheme(.dark)
            .onOpenURL { url in
                Task {
                    await engine.handleIncomingURL(url)
                }
            }
        }
    }
}
