import AppKit
import ClipStripCore
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var controller: AppController?
    private var stripPanel: StripPanel?
    private var settingsWindow: NSWindow?
    private var statusItem: NSStatusItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        installHiddenEditMenu()

        do {
            let ctrl = try AppController()
            self.controller = ctrl

            let panel = StripPanel(controller: ctrl)
            self.stripPanel = panel

            ctrl.onTogglePanel = { [weak panel] in
                panel?.toggle()
            }
            ctrl.onHidePanel = { [weak panel] in
                panel?.hideStrip()
            }
            ctrl.onOpenSettings = { [weak self] in
                self?.openSettingsWindow()
            }

            setupStatusBarItem(controller: ctrl)
            ctrl.startServices()
        } catch {
            let alert = NSAlert()
            alert.messageText = "ClipStrip 启动失败"
            alert.informativeText = error.localizedDescription
            alert.runModal()
            NSApp.terminate(nil)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        controller?.stopServices()
    }

    private func setupStatusBarItem(controller: AppController) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            button.image = NSImage(systemSymbolName: "clipboard.fill", accessibilityDescription: "ClipStrip")
            button.toolTip = "ClipStrip 剪贴板"
        }

        let menu = NSMenu()
        let showTitle = "显示剪贴板 (\(HotKeyManager.formatShortcut(keyCode: controller.settings.hotKeyCode, modifiers: controller.settings.hotKeyModifiers)))"
        let openItem = NSMenuItem(title: showTitle, action: #selector(togglePanelAction), keyEquivalent: "")
        openItem.target = self
        menu.addItem(openItem)

        let pauseItem = NSMenuItem(title: "暂停监听剪贴板", action: #selector(togglePauseAction(_:)), keyEquivalent: "")
        pauseItem.target = self
        menu.addItem(pauseItem)

        menu.addItem(.separator())

        let settingsItem = NSMenuItem(title: "设置…", action: #selector(openSettingsAction), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        let updateItem = NSMenuItem(title: "检查更新…", action: #selector(checkForUpdatesAction), keyEquivalent: "")
        updateItem.target = self
        menu.addItem(updateItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "退出 ClipStrip", action: #selector(quitAction), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        item.menu = menu
        self.statusItem = item
    }

    @objc private func togglePanelAction() {
        stripPanel?.toggle()
    }

    @objc private func togglePauseAction(_ sender: NSMenuItem) {
        guard let controller else { return }
        controller.monitor.isPaused.toggle()
        sender.state = controller.monitor.isPaused ? .on : .off
        if let button = statusItem?.button {
            let symbol = controller.monitor.isPaused ? "clipboard" : "clipboard.fill"
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "ClipStrip")
        }
    }

    @objc private func openSettingsAction() {
        controller?.selectedSettingsTab = .general
        openSettingsWindow()
    }

    @objc private func checkForUpdatesAction() {
        guard let controller else { return }
        controller.selectedSettingsTab = .updates
        openSettingsWindow()
        Task {
            await controller.checkForUpdates(silent: false)
        }
    }

    @objc private func quitAction() {
        NSApp.terminate(nil)
    }

    private func openSettingsWindow() {
        guard let controller else { return }
        if let settingsWindow {
            settingsWindow.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let hosting = NSHostingController(rootView: SettingsView(controller: controller))
        let win = NSWindow(contentViewController: hosting)
        win.title = "ClipStrip 设置"
        win.styleMask = [.titled, .closable, .miniaturizable]
        win.isReleasedWhenClosed = false
        win.center()
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.settingsWindow = win
    }

    /// Ensures standard ⌘A / ⌘C / ⌘V / ⌘X / ⌘Z responder chain shortcuts work in LSUIElement windows.
    private func installHiddenEditMenu() {
        let mainMenu = NSMenu()
        let appMenuItem = NSMenuItem()
        mainMenu.addItem(appMenuItem)
        let appMenu = NSMenu()
        appMenuItem.submenu = appMenu

        let editMenuItem = NSMenuItem(title: "Edit", action: nil, keyEquivalent: "")
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        NSApp.mainMenu = mainMenu
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
