import RealityKit
import SwiftUI

struct ImmersiveView: View {
    @Environment(AppModel.self) private var appModel

    var body: some View {
        RealityView { content in
            content.add(appModel.sceneRoot)
            appModel.updateSubscription = content.subscribe(to: SceneEvents.Update.self) { [appModel] event in
                MainActor.assumeIsolated {
                    appModel.update(deltaTime: Float(event.deltaTime))
                }
            }
        }
        .task {
            await appModel.tracker.start()
        }
        .onDisappear {
            appModel.tracker.stop()
            appModel.updateSubscription?.cancel()
            appModel.updateSubscription = nil
        }
    }
}
