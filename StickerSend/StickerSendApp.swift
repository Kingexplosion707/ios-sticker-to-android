import SwiftUI

@main
struct StickerSendApp: App {
    @StateObject private var model = SendModel()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(model)
        }
    }
}
