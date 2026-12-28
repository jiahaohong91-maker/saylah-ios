import SwiftUI

@main
struct SayLahApp: App {
    @StateObject private var model = AppModel.shared
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .environmentObject(model.dictation)
                .tint(Color("AccentColor"))
                .onOpenURL { url in model.handle(url: url) }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                model.dictation.appBecameActive()
                model.importKeyboardDictations()
                model.importLearnedWords()
            case .background:
                model.dictation.appEnteredBackground()
            default:
                break
            }
        }
    }
}
