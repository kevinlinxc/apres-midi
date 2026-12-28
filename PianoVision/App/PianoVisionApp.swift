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
        // Coming back from playback: reappear just right of the pill, roughly where it was.
        .defaultWindowPlacement { _, context in
            if let pill = context.windows.first(where: { [PlaybackPill.windowID, PlayalongPill.windowID].contains($0.id) }) {
                return WindowPlacement(.trailing(pill))
            }
            return WindowPlacement()
        }

        WindowGroup(id: PracticeView.windowID) {
            PracticeView()
                .environment(appModel)
        }
        .defaultSize(width: 860, height: 1220)

        WindowGroup(id: PlaybackPill.windowID) {
            PlaybackPill()
                .environment(appModel)
        }
        .windowStyle(.plain)
        .windowResizability(.contentSize)
        .defaultWindowPlacement { _, context in
            if let home = context.windows.first(where: { $0.id == "home" }) {
                return WindowPlacement(.leading(home))
            }
            return WindowPlacement(.utilityPanel)
        }

        WindowGroup(id: PlayalongPill.windowID) {
            PlayalongPill()
                .environment(appModel)
        }
        .windowStyle(.plain)
        .windowResizability(.contentSize)
        .defaultWindowPlacement { _, context in
            if let home = context.windows.first(where: { $0.id == "home" }) {
                return WindowPlacement(.leading(home))
            }
            return WindowPlacement(.utilityPanel)
        }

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
