import RealityKit
import SwiftUI

struct ImmersiveView: View {
    @Environment(AppModel.self) private var appModel

    var body: some View {
        RealityView { content, attachments in
            content.add(appModel.sceneRoot)
            if let sheet = attachments.entity(for: "sheet") {
                // A bit smaller than the attachment's natural size, like a music stand's page.
                sheet.scale = .init(repeating: 0.75)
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
                    let stage = appModel.stage
                    let hand = value.convert(value.location3D, from: .local, to: .scene)
                    if stage.isSheetHandle(value.entity) {
                        stage.dragSheet(to: hand)
                    } else if stage.isCanvas(value.entity) {
                        stage.dragCanvas(to: hand)
                    }
                }
                .onEnded { _ in
                    appModel.stage.endDrag()
                    appModel.stage.endSheetDrag()
                }
        )
        .task {
            await appModel.tracker.start()
        }
        .onDisappear {
            appModel.playalong.pause()
            appModel.tracker.stop()
            appModel.updateSubscription?.cancel()
            appModel.updateSubscription = nil
        }
    }
}
