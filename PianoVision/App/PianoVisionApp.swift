import SwiftUI

@main
struct PianoVisionApp: App {
    @State private var appModel = AppModel()
    @State private var immersionStyle: ImmersionStyle = .mixed

    var body: some Scene {
        WindowGroup(id: "home") {
            ApresHomeView()
                .environment(appModel)
        }
        .defaultSize(width: 1180, height: 1000)

        ImmersiveSpace(id: AppModel.immersiveSpaceID) {
            ImmersiveView()
                .environment(appModel)
                .onAppear { appModel.immersiveState = .open }
                .onDisappear { appModel.immersiveState = .closed }
        }
        .immersionStyle(selection: $immersionStyle, in: .mixed, .full)
        .upperLimbVisibility(.visible)
        .onChange(of: appModel.stage.darkRoom, initial: true) { _, dark in
            immersionStyle = dark ? .full : .mixed
        }
    }
}
