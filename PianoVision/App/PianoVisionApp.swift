import SwiftUI

@main
struct PianoVisionApp: App {
    @State private var appModel = AppModel()
    @State private var immersionStyle: ImmersionStyle = .mixed

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(appModel)
        }
        .defaultSize(width: 720, height: 900)

        ImmersiveSpace(id: AppModel.immersiveSpaceID) {
            ImmersiveView()
                .environment(appModel)
                .onAppear { appModel.immersiveState = .open }
                .onDisappear { appModel.immersiveState = .closed }
        }
        .immersionStyle(selection: $immersionStyle, in: .mixed)
    }
}
