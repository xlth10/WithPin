import AppKit
import CoreGraphics
import QuartzCore
import SwiftUI
import UserNotifications
import WithPinCore

final class FloatingPinPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

@MainActor
final class PinApp: NSObject, NSApplicationDelegate, NSWindowDelegate, UNUserNotificationCenterDelegate {
    private var model: PinModel!
    private var panel: FloatingPinPanel!
    private var edge: NSPanel!
    private var status: NSStatusItem!
    private var expanded = false
    private var animatingHide = false
    private var shownAt = Date.distantPast
    private var lastApplication: NSRunningApplication?
    private var focusObserver: NSObjectProtocol?
    private var spaceObserver: NSObjectProtocol?
    private var clickObserver: Any?
    private var timer: Timer?
    private var edgeTimer: Timer?
    private var dockedScreen: NSScreen?
    private var hiddenForFullscreen = false
    private var deferredURL: URL?
    private var cleanNote: (() -> Bool)?
    private var saveLargeNote: (() -> Bool)?
    private var largeNoteWindow: NSWindow?
    private let preferences = UserDefaults.standard

    private var edgeYRatio: CGFloat {
        get {
            let stored = preferences.object(forKey: "edgeYRatio") as? Double
            return CGFloat(min(0.88, max(0.12, stored ?? 0.5)))
        }
        set {
            preferences.set(Double(min(0.88, max(0.12, newValue))), forKey: "edgeYRatio")
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("WithPin")
        model = PinModel(root: root)
        UNUserNotificationCenter.current().delegate = self

        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        status.button?.image = NSImage(systemSymbolName: "pin.fill", accessibilityDescription: "WithPin")
        status.button?.toolTip = "WithPin · 续页"
        status.button?.target = self
        status.button?.action = #selector(switchPanel)

        edge = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 34, height: 100), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        edge.isOpaque = false
        edge.backgroundColor = .clear
        edge.hasShadow = false
        edge.level = .floating
        edge.hidesOnDeactivate = false
        edge.collectionBehavior = [.canJoinAllSpaces, .ignoresCycle]
        edge.contentView = NSHostingView(rootView: EdgeView(
            model: model,
            open: { [weak self] in self?.show() },
            onDrag: { [weak self] deltaY in self?.dragEdge(by: deltaY) }
        ))

        panel = FloatingPinPanel(contentRect: NSRect(x: 0, y: 0, width: 392, height: 696), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = "WithPin · 续页"
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovable = false
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle]
        panel.delegate = self
        panel.contentView = NSHostingView(rootView: PinPanel(
            model: model,
            hide: { [weak self] in self?.hide() },
            move: { [weak self] in self?.refreshDock() },
            openLargerNote: { [weak self] note in self?.openLarger(note) },
            registerNoteSave: { [weak self] save in self?.cleanNote = save }
        ))
        model.start()
        model.refreshDisplays()
        refreshDock()
        if let deferredURL { self.deferredURL = nil; handle(deferredURL) }

        focusObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if self.expanded, !self.model.pinned, !NSApp.isActive,
                   Date().timeIntervalSince(self.shownAt) > 0.35 {
                    self.hide(restoreFocus: false)
                }
                self.refreshEdge()
            }
        }
        spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.refreshEdge() }
        }
        edgeTimer = Timer(timeInterval: 0.9, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshEdge() }
        }
        if let edgeTimer { RunLoop.main.add(edgeTimer, forMode: .common) }
        clickObserver = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in
                let point = NSEvent.mouseLocation
                guard let self, self.expanded, !self.model.pinned, self.largeNoteWindow?.isVisible != true,
                      Date().timeIntervalSince(self.shownAt) > 0.35,
                      !self.panel.frame.contains(point), !self.edge.frame.contains(point) else { return }
                self.hide(restoreFocus: false)
            }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.model.checkBackup() }
        }
        makeMenu()
    }

    private func makeMenu() {
        let menu = NSMenu()
        let app = NSMenuItem()
        menu.addItem(app)
        let appMenu = NSMenu()
        let settings = NSMenuItem(title: "设置…", action: #selector(openSettings), keyEquivalent: ",")
        settings.target = self
        appMenu.addItem(settings)
        appMenu.addItem(NSMenuItem(title: "退出 WithPin", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        app.submenu = appMenu
        let edit = NSMenuItem()
        menu.addItem(edit)
        let editMenu = NSMenu(title: "编辑")
        for (name, selector, key) in [("撤销", "undo:", "z"), ("剪切", "cut:", "x"), ("复制", "copy:", "c"), ("粘贴", "paste:", "v"), ("全选", "selectAll:", "a")] {
            editMenu.addItem(NSMenuItem(title: name, action: NSSelectorFromString(selector), keyEquivalent: key))
        }
        edit.submenu = editMenu
        NSApp.mainMenu = menu
    }

    @objc private func openSettings() {
        guard cleanNote?() != false, closeLargeNote() else { return }
        model.route = .settings
        show()
    }

    @objc private func switchPanel() { expanded ? hide() : show() }

    private func currentScreen() -> NSScreen? {
        let screens = NSScreen.screens
        if model.displayMode == .fixed {
            if let id = model.displayID, let screen = screens.first(where: { $0.pinDisplayID == id }) { return screen }
            return screens.first(where: { $0.pinDisplayID == CGMainDisplayID() }) ?? NSScreen.main ?? screens.first
        }
        let pointer = NSEvent.mouseLocation
        return screens.first(where: { $0.frame.contains(pointer) }) ?? NSScreen.main ?? screens.first
    }

    private func panelTargetFrame(in screen: NSScreen) -> NSRect {
        let frame = screen.visibleFrame
        let right = model.side == .right
        let inset: CGFloat = 10
        let width = min(392, frame.width - inset * 2)
        let height = min(700, frame.height - 24)
        let x = right ? frame.maxX - width - inset : frame.minX + inset
        return NSRect(x: x, y: frame.midY - height / 2, width: width, height: height)
    }

    private func edgeFrame(in screen: NSScreen) -> NSRect {
        let frame = screen.visibleFrame
        let right = model.side == .right
        let width: CGFloat = 34
        let height: CGFloat = 100
        let minY = frame.minY + 24
        let maxY = max(minY, frame.maxY - height - 24)
        let y = minY + (maxY - minY) * edgeYRatio
        return NSRect(x: right ? frame.maxX - width : frame.minX, y: round(y), width: width, height: height)
    }

    private func dragEdge(by deltaY: CGFloat) {
        guard let screen = dockedScreen else { return }
        let frame = screen.visibleFrame
        let minY = frame.minY + 24
        let maxY = max(minY + 1, frame.maxY - edge.frame.height - 24)
        let nextY = min(maxY, max(minY, edge.frame.origin.y + deltaY))
        edgeYRatio = (nextY - minY) / (maxY - minY)
        edge.setFrameOrigin(NSPoint(x: edge.frame.origin.x, y: round(nextY)))
    }

    private func show() {
        guard let screen = currentScreen(), closeLargeNote() else { return }
        if !expanded, let current = NSWorkspace.shared.frontmostApplication, current.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            lastApplication = current
        }
        animatingHide = false
        expanded = true
        shownAt = Date()
        model.haptic()
        edge.orderOut(nil)
        position(on: screen, movePanel: false)
        let target = panelTargetFrame(in: screen)
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if reduced {
            panel.setFrame(target, display: true)
            panel.alphaValue = 1
            NSApp.activate(ignoringOtherApps: true)
            panel.makeKeyAndOrderFront(nil)
        } else {
            let offset: CGFloat = model.side == .right ? 26 : -26
            let start = target.offsetBy(dx: offset, dy: 0)
            panel.setFrame(start, display: false)
            panel.alphaValue = 0
            NSApp.activate(ignoringOtherApps: true)
            panel.makeKeyAndOrderFront(nil)
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.22
                ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 1, 0.3, 1)
                panel.animator().setFrame(target, display: true)
                panel.animator().alphaValue = 1
            }
        }
        panel.makeFirstResponder(nil)
        DispatchQueue.main.async { [weak self] in self?.panel.makeFirstResponder(nil) }
    }

    private func hide(restoreFocus: Bool = true) {
        guard expanded, cleanNote?() != false else { return }
        expanded = false
        animatingHide = true
        let finishHide = { [weak self] in
            guard let self, self.animatingHide else { return }
            self.animatingHide = false
            self.panel.orderOut(nil)
            self.panel.alphaValue = 1
            if restoreFocus && NSApp.isActive { self.lastApplication?.activate() }
            self.refreshEdge()
        }
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            finishHide()
            return
        }
        let offset: CGFloat = model.side == .right ? 20 : -20
        let exitFrame = panel.frame.offsetBy(dx: offset, dy: 0)
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.15
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.4, 0, 1, 1)
            panel.animator().setFrame(exitFrame, display: true)
            panel.animator().alphaValue = 0
        }, completionHandler: {
            Task { @MainActor in finishHide() }
        })
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if sender === panel { hide(); return false }
        return saveLargeNote?() != false
    }

    private func position(on screen: NSScreen, movePanel: Bool) {
        dockedScreen = screen
        let edgeTarget = edgeFrame(in: screen)
        if edge.frame != edgeTarget { edge.setFrame(edgeTarget, display: true) }
        if movePanel { panel.setFrame(panelTargetFrame(in: screen), display: true) }
    }

    private func refreshDock() {
        guard let screen = currentScreen() else { return }
        position(on: screen, movePanel: expanded && !animatingHide)
        refreshEdge()
    }

    private func refreshEdge() {
        guard !expanded, !animatingHide, let screen = currentScreen() else { return }
        position(on: screen, movePanel: false)
        if let note = largeNoteWindow, note.isVisible && !note.isMiniaturized {
            if !hiddenForFullscreen && !edge.isVisible { edge.orderFrontRegardless() }
            return
        }
        hiddenForFullscreen = isFullscreen(on: screen)
        if hiddenForFullscreen {
            if edge.isVisible { edge.orderOut(nil) }
        } else if !edge.isVisible {
            edge.orderFrontRegardless()
        }
    }

    private func isFullscreen(on screen: NSScreen) -> Bool {
        guard let id = screen.pinDisplayID,
              let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return false }
        // Quartz window and display bounds both use the primary screen's top-left origin.
        let bounds = CGDisplayBounds(id)
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let presentation = NSApp.currentSystemPresentationOptions

        // The list is front to back. A different display's foreground window cannot
        // mask the top window on this display, including a separate fullscreen Space.
        for window in windows {
            guard window[kCGWindowLayer as String] as? Int == 0,
                  let pid = window[kCGWindowOwnerPID as String] as? pid_t, pid != ownPID,
                  let rect = window[kCGWindowBounds as String] as? [String: Any],
                  let frame = CGRect(dictionaryRepresentation: rect as CFDictionary), frame.contains(center) else { continue }
            if frame.insetBy(dx: -2, dy: -2).contains(bounds) { return true }
            if pid == frontPID && (presentation.contains(.fullScreen) || presentation.contains(.hideMenuBar)) {
                let visible = screen.visibleFrame
                let workArea = CGRect(x: bounds.minX + visible.minX - screen.frame.minX,
                                      y: bounds.minY + screen.frame.maxY - visible.maxY,
                                      width: visible.width, height: visible.height)
                if frame.insetBy(dx: -2, dy: -2).contains(workArea) { return true }
            }
            return false
        }
        return false
    }

    func applicationDidChangeScreenParameters(_ notification: Notification) {
        guard model != nil, panel != nil else { return }
        model.refreshDisplays()
        refreshDock()
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        cleanNote?() == false || saveLargeNote?() == false ? .terminateCancel : .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        edgeTimer?.invalidate()
        if let spaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(spaceObserver) }
    }

    @discardableResult private func closeLargeNote() -> Bool {
        guard saveLargeNote?() != false else { return false }
        largeNoteWindow?.close()
        return true
    }

    private func openLarger(_ note: PinNote) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 660, height: 540), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = note.label
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentView = NSHostingView(rootView: NoteEditor(model: model, initial: note, focused: true, mode: .constant(.edit), openLarger: nil,
            registerSave: { [weak self] save in self?.saveLargeNote = save },
            finish: { [weak self] in self?.closeLargeNote() }, revealTasks: { [weak self] in self?.show() }))
        largeNoteWindow = window
        window.center()
        window.makeKeyAndOrderFront(nil)
        hide(restoreFocus: false)
        model.route = .list
    }

    func windowWillClose(_ notification: Notification) {
        if let window = notification.object as? NSWindow, window === largeNoteWindow {
            saveLargeNote = nil
            largeNoteWindow = nil
            refreshEdge()
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            if model == nil { deferredURL = url } else { handle(url) }
        }
    }

    private func handle(_ url: URL) {
        guard url.scheme == "withpin" else { return }
        if url.host == "connect" { openSettings() }
        if url.host == "task", let id = UUID(uuidString: url.lastPathComponent), cleanNote?() != false, closeLargeNote() { model.show(id); show() }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound, .list]
    }
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard let raw = response.notification.request.content.userInfo["task"] as? String, let id = UUID(uuidString: raw) else { return }
        let version = response.notification.request.content.userInfo["version"] as? Int
        await MainActor.run {
            guard cleanNote?() != false, closeLargeNote() else { return }
            if response.actionIdentifier == UNNotificationDefaultActionIdentifier {
                model?.show(id)
            } else {
                model?.handleNotification(action: response.actionIdentifier, id: id, version: version)
            }
            if model != nil { show() }
        }
    }
}

let app = NSApplication.shared
let delegate = MainActor.assumeIsolated { PinApp() }
app.delegate = delegate
app.run()
