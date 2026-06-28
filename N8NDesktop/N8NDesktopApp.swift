import SwiftUI

@main
struct N8NDesktopApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        WindowGroup("n8n") {
            ContentView()
                .environmentObject(N8NManager.shared)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1280, height: 800)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandMenu("n8n") {
                Button("n8n aktualisieren") {
                    N8NManager.shared.update()
                }
                .keyboardShortcut("u", modifiers: [.command, .shift])

                Divider()

                Button("n8n neu starten") {
                    N8NManager.shared.restart()
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])
            }
        }
    }
}
