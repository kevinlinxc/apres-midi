import RealityKit
import SwiftUI

struct ImmersiveView: View {
    @Environment(AppModel.self) private var appModel

    var body: some View {
        RealityView { content, attachments in
            content.add(appModel.sceneRoot)
            if let sheet = attachments.entity(for: "sheet") {
                appModel.stage.sheetHolder.addChild(sheet)
            }
            appModel.updateSubscription = content.subscribe(to: SceneEvents.Update.self) { [appModel] event in
                MainActor.assumeIsolated {
                    appModel.update(deltaTime: Float(event.deltaTime))
                }
            }
        } attachments: {
            Attachment(id: "sheet") {
                SheetMusicView(stage: appModel.stage)
            }
        }
        .gesture(
            DragGesture(minimumDistance: 0)
                .targetedToAnyEntity()
                .onChanged { value in
                    guard appModel.stage.isCanvas(value.entity) else { return }
                    let hand = value.convert(value.location3D, from: .local, to: .scene)
                    appModel.stage.dragCanvas(to: hand)
                }
                .onEnded { _ in appModel.stage.endDrag() }
        )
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
