import AppKit
import Carbon.HIToolbox
import SwiftUI

/// Non-activating bottom slide-up floating panel with IME-safe keyboard arbitration.
@MainActor
public final class StripPanel: NSPanel {
    public static let panelHeight: CGFloat = 336

    private var localKeyMonitor: Any?
    private var globalClickMonitor: Any?
    private let controller: AppController
    private var isVisibleAnimated = false

    public init(controller: AppController) {
        self.controller = controller
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 1200, height: Self.panelHeight),
            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )

        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isMovable = false
        acceptsMouseMovedEvents = true

        let rootView = StripRootView(controller: controller)
        let hosting = NSHostingView(rootView: rootView)
        hosting.autoresizingMask = [.width, .height]
        contentView = hosting
    }

    public override var canBecomeKey: Bool { true }
    public override var canBecomeMain: Bool { false }

    public func toggle() {
        if isVisibleAnimated {
            hideStrip()
        } else {
            showStrip()
        }
    }

    public func showStrip() {
        controller.pasteService.captureFrontmostApplicationIfExternal()
        controller.resetPanelSessionState()

        let screen = targetScreen()
        let frame = screen.visibleFrame
        let targetRect = NSRect(
            x: frame.minX + 12,
            y: frame.minY + 10,
            width: max(640, frame.width - 24),
            height: Self.panelHeight
        )
        let startRect = NSRect(
            x: targetRect.minX,
            y: frame.minY - Self.panelHeight - 16,
            width: targetRect.width,
            height: Self.panelHeight
        )

        setFrame(startRect, display: true)
        alphaValue = 0
        orderFrontRegardless()
        makeKey()
        isVisibleAnimated = true

        installMonitors()

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.20
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            animator().setFrame(targetRect, display: true)
            animator().alphaValue = 1.0
        }
    }

    public func hideStrip() {
        guard isVisibleAnimated || isVisible else { return }
        isVisibleAnimated = false
        removeMonitors()

        let current = frame
        let endRect = NSRect(
            x: current.minX,
            y: current.minY - Self.panelHeight - 20,
            width: current.width,
            height: current.height
        )

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.15
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            animator().setFrame(endRect, display: true)
            animator().alphaValue = 0.0
        } completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if !self.isVisibleAnimated {
                    self.orderOut(nil)
                    self.controller.clearTransientCachesOnHide()
                }
            }
        }
    }

    private func targetScreen() -> NSScreen {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first(where: { $0.frame.contains(mouse) })
            ?? NSScreen.main
            ?? NSScreen.screens[0]
    }

    private func installMonitors() {
        removeMonitors()

        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isVisibleAnimated, event.window === self else {
                return event
            }
            return self.handleKeyDown(event) ? nil : event
        }

        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isVisibleAnimated else { return }
                if self.controller.previewItem == nil {
                    self.hideStrip()
                }
            }
        }
    }

    private func removeMonitors() {
        if let localKeyMonitor {
            NSEvent.removeMonitor(localKeyMonitor)
            self.localKeyMonitor = nil
        }
        if let globalClickMonitor {
            NSEvent.removeMonitor(globalClickMonitor)
            self.globalClickMonitor = nil
        }
    }

    private func handleKeyDown(_ event: NSEvent) -> Bool {
        // Never steal key events while Chinese/Japanese IME composition is active!
        if let textView = firstResponder as? NSTextView, textView.hasMarkedText() {
            return false
        }

        let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let searchEmpty = controller.searchQuery.isEmpty

        // ⌘1 .. ⌘9 quick paste (with optional Shift for plain-text)
        if mods.contains(.command),
           let chars = event.charactersIgnoringModifiers,
           let digit = Int(chars), (1...9).contains(digit) {
            let asPlain = mods.contains(.shift) ? true : nil
            controller.pasteQuickIndex(digit, asPlainText: asPlain)
            return true
        }

        switch Int(event.keyCode) {
        case kVK_Escape:
            if controller.previewItem != nil {
                controller.previewItem = nil
            } else if !searchEmpty {
                controller.searchQuery = ""
            } else {
                hideStrip()
            }
            return true

        case kVK_Return, kVK_ANSI_KeypadEnter:
            let asPlain = mods.contains(.shift) ? true : nil
            controller.pasteSelected(asPlainText: asPlain)
            return true

        case kVK_LeftArrow:
            if searchEmpty || mods.contains(.option) {
                controller.moveSelection(delta: -1)
                return true
            }
            return false

        case kVK_RightArrow:
            if searchEmpty || mods.contains(.option) {
                controller.moveSelection(delta: 1)
                return true
            }
            return false

        case kVK_Space:
            if searchEmpty {
                if controller.previewItem != nil {
                    controller.previewItem = nil
                } else if controller.clips.indices.contains(controller.selectedIndex) {
                    controller.previewItem = controller.clips[controller.selectedIndex]
                }
                return true
            }
            return false

        case kVK_Delete, kVK_ForwardDelete:
            if mods.contains(.command) || searchEmpty {
                controller.deleteSelectedClip()
                return true
            }
            return false

        default:
            return false
        }
    }
}
