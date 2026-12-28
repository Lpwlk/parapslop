import AppKit
import SceneKit

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    var window: NSWindow!, game: Game!
    func applicationDidFinishLaunching(_ n: Notification) {
        let r = NSRect(x: 0, y: 0, width: 1280, height: 800)
        window = NSWindow(contentRect: r, styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "Parapslop"
        window.minSize = NSSize(width: 800, height: 560)
        window.collectionBehavior = .fullScreenPrimary
        window.delegate = self
        let v = GameView(frame: r)
        game = Game(size: r.size, seed: arg("--seed").flatMap { UInt64($0) } ?? UInt64.random(in: 1...999_999), audio: Audio(), progress: Progress(save: true), map: arg("--map") ?? UserDefaults.standard.string(forKey: "map"))
        v.game = game
        v.apply(game.settings)
        game.display = { [weak v] s in DispatchQueue.main.async { v?.apply(s) } }
        window.contentView = v
        window.acceptsMouseMovedEvents = true
        window.center()
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(v)
        NSApp.activate(ignoringOtherApps: true)
    }
    /// Full screen from the start. Asked while the window is still opening, the system ignores it, so this waits for the app to be
    /// in front, looks whether it worked, and asks again if not.
    private var asked = false
    func applicationDidBecomeActive(_ n: Notification) {
        if asked || args.contains("--window") { return }
        asked = true
        fill(6)
    }
    private func fill(_ tries: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [self] in
            if window.styleMask.contains(.fullScreen) || tries == 0 { return }
            if window.isVisible, NSApp.isActive { window.toggleFullScreen(nil) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [self] in fill(tries - 1) }
        }
    }
    func applicationWillTerminate(_ n: Notification) { Canvas.finish() }
    func windowDidResignKey(_ n: Notification) { game?.focusLost() }
    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { true }
}

_ = launched                                    // starts the clock for the load time
if !runChecks() {
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    let menu = NSMenu(), item = NSMenuItem(), sub = NSMenu()
    sub.addItem(withTitle: "Toggle Full Screen", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
    sub.addItem(withTitle: "Quit Parapslop", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    item.submenu = sub
    menu.addItem(item)
    app.mainMenu = menu
    let d = AppDelegate()
    app.delegate = d
    withExtendedLifetime(d) { app.run() }
}
