import Cocoa
import SwiftUI

class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupStatusBar()
        N8NManager.shared.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        N8NManager.shared.stop()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            NSApp.windows.first?.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        NSApp.setActivationPolicy(.accessory)
        return false
    }

    private func setupStatusBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem?.button {
            button.image = NSImage(systemSymbolName: "network", accessibilityDescription: "n8n")
        }

        let menu = NSMenu()

        let openItem = NSMenuItem(title: "n8n öffnen", action: #selector(showWindow), keyEquivalent: "")
        menu.addItem(openItem)

        menu.addItem(NSMenuItem.separator())

        let updateItem = NSMenuItem(title: "n8n aktualisieren", action: #selector(updateN8N), keyEquivalent: "")
        menu.addItem(updateItem)

        let restartItem = NSMenuItem(title: "n8n neu starten", action: #selector(restartN8N), keyEquivalent: "")
        menu.addItem(restartItem)

        menu.addItem(NSMenuItem.separator())

        menu.addItem(NSMenuItem(title: "Beenden", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))

        statusItem?.menu = menu
    }

    @objc private func showWindow() {
        NSApp.setActivationPolicy(.regular)
        NSApp.windows.first?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func updateN8N() {
        N8NManager.shared.update()
    }

    @objc private func restartN8N() {
        N8NManager.shared.restart()
    }
}
