import SwiftUI

@main
struct EffectCraftApp: App {
    @StateObject private var engine = EffectCraftEngine()

    var body: some Scene {
        WindowGroup {
            StudioView()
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
