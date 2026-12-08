import AppKit
import SwiftUI

final class DynamicIslandPanel: NSPanel {
    var onDragMoved: ((NSPoint) -> Void)?
    var onDragEnded: ((NSPoint) -> Void)?
    var onEscapePressed: (() -> Void)?
    var isDragEnabled: Bool = false
    var allowKeyWindow: Bool = false

    private var dragStartMouseLocation: NSPoint?
    private var dragStartWindowOrigin: NSPoint?
    private var didDrag = false

    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isMovableByWindowBackground = false
        becomesKeyOnlyIfNeeded = true
        appearance = NSAppearance(named: .darkAqua)
    }

    override var canBecomeKey: Bool { allowKeyWindow }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onEscapePressed?()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if allowKeyWindow,
           event.type == .keyDown,
           event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           let chars = event.charactersIgnoringModifiers?.lowercased() {
            switch chars {
            case "v":
                if NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: self) { return true }
            case "c":
                if NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: self) { return true }
            case "x":
                if NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: self) { return true }
            case "a":
                if NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: self) { return true }
            default:
                break
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    override func sendEvent(_ event: NSEvent) {
        guard isDragEnabled else {
            super.sendEvent(event)
            return
        }

        switch event.type {
        case .leftMouseDown:
            dragStartMouseLocation = NSEvent.mouseLocation
            dragStartWindowOrigin = frame.origin
            didDrag = false
            super.sendEvent(event)

        case .leftMouseDragged:
            guard let startMouse = dragStartMouseLocation,
                  let startOrigin = dragStartWindowOrigin else {
                super.sendEvent(event)
                return
            }
            let currentMouse = NSEvent.mouseLocation
            let dx = currentMouse.x - startMouse.x
            let dy = currentMouse.y - startMouse.y
            if !didDrag && hypot(dx, dy) >= 4.5 {
                didDrag = true
            }
            if didDrag {
                var newOrigin = NSPoint(x: startOrigin.x + dx, y: startOrigin.y + dy)
                newOrigin = clampOriginToScreen(newOrigin)
                setFrameOrigin(newOrigin)
                onDragMoved?(newOrigin)
                return
            }
            super.sendEvent(event)

        case .leftMouseUp:
            let wasDragging = didDrag
            dragStartMouseLocation = nil
            dragStartWindowOrigin = nil
            didDrag = false
            if wasDragging {
                onDragEnded?(frame.origin)
                return
            }
            super.sendEvent(event)

        default:
            super.sendEvent(event)
        }
    }

    func clampOriginToScreen(_ origin: NSPoint) -> NSPoint {
        let targetScreen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })
            ?? screen
            ?? NSScreen.main
        guard let visible = targetScreen?.visibleFrame else { return origin }
        let minX = visible.minX + 8
        let maxX = visible.maxX - frame.width - 8
        let minY = visible.minY + 8
        let maxY = visible.maxY - frame.height - 8
        return NSPoint(
            x: min(max(origin.x, minX), maxX),
            y: min(max(origin.y, minY), maxY)
        )
    }
}
