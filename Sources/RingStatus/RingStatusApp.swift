import AppKit
import SwiftUI

@main
enum Main {
    /// `--mcp` runs the MCP server for Claude and ChatGPT before any app setup: no menu bar item, no updates, no keychain.
    @MainActor static func main() {
        let arguments = CommandLine.arguments.dropFirst()
        if arguments.first == "--mcp" { MCPServer.run(for: arguments.dropFirst().first.flatMap(AIConnect.Client.init(rawValue:))) }
        RingStatusApp.main()
    }
}

struct RingStatusApp: App {
    @NSApplicationDelegateAdaptor private var appDelegate: AppDelegate

    var body: some Scene {
        MenuBarExtra {
            MenuPanel(store: .shared)
        } label: {
            MenuBarLabel(store: .shared)
        }
        .menuBarExtraStyle(.window)
    }
}

/// What the menu bar ring shows: gray when all is well, orange when something needs doing,
/// and filling in teal during a timed break.
enum MenuBarState: Equatable {
    case waiting
    case ok(lowBattery: Bool)
    case nudge
    case timedBreak(progress: Double)
}

private struct MenuBarLabel: View {
    let store: OuraStore
    @State private var now = Date()
    @State private var dimmed = false

    private var state: MenuBarState {
        if let timedBreak = store.activeBreak?.interval, now < timedBreak.end {
            return .timedBreak(progress: now.timeIntervalSince(timedBreak.start) / timedBreak.duration)
        }
        guard let snapshot = store.snapshot else { return .waiting }
        if !snapshot.nudges.isEmpty { return .nudge }
        return .ok(lowBattery: snapshot.battery?.isLow == true)
    }

    var body: some View {
        Image(nsImage: .menuBarStatus(state, dimmed: dimmed))
            .task(id: store.activeBreak) {
                now = Date()
                guard let timedBreak = store.activeBreak?.interval else { return }
                while Date() < timedBreak.end {
                    guard (try? await Task.sleep(for: .seconds(1))) != nil else { return }
                    now = Date()
                }
            }
            .task(id: state == .nudge) { await pulse() }
    }

    /// Two soft blinks when something new needs attention, then still.
    private func pulse() async {
        guard state == .nudge, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        for _ in 0..<2 {
            dimmed = true
            try? await Task.sleep(for: .milliseconds(350))
            dimmed = false
            try? await Task.sleep(for: .milliseconds(350))
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// A sign-out right before quitting must not leave the tokens in the keychain.
    func applicationWillTerminate(_ notification: Notification) {
        keychainQueue.sync {}
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        NudgeNotifier.registerDefaults()
        OuraStore.shared.start()
        _ = Updates.controller
        if TestHooks.signsIn { OuraStore.shared.signIn() }
        switch TestHooks.notification {
        case .move: NudgeNotifier.post(.move(minutes: 65))
        case .breathe: NudgeNotifier.post(.breathe(minutes: 30))
        case .charge: NudgeNotifier.post(.charge(level: 14))
        case nil: break
        }
        if let appearance = TestHooks.appearance {
            NSApp.appearance = NSAppearance(named: appearance == "dark" ? .darkAqua : .aqua)
        }
        if TestHooks.opensPanel {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { Self.statusButton()?.performClick(nil) }
        }
        if let path = TestHooks.snapshotPath {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { Self.snapshotPanel(to: path) }
        }
    }

    /// Writes the open panel to a PNG, for screenshots without screen-recording permission.
    private static func snapshotPanel(to path: String) {
        guard let window = NSApp.windows.first(where: { String(describing: type(of: $0)).contains("MenuBarExtraWindow") }),
              let view = window.contentView?.superview,
              let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)
        else { return }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        if let button = statusButton(), let icon = button.bitmapImageRepForCachingDisplay(in: button.bounds) {
            button.cacheDisplay(in: button.bounds, to: icon)
            try? icon.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path.replacingOccurrences(of: ".png", with: "-menubar.png")))
        }
    }

    private static func statusButton() -> NSStatusBarButton? {
        func findButton(in view: NSView?) -> NSStatusBarButton? {
            guard let view else { return nil }
            if let button = view as? NSStatusBarButton { return button }
            return view.subviews.lazy.compactMap(findButton).first
        }
        return NSApp.windows
            .filter { String(describing: type(of: $0)).contains("StatusBar") }
            .lazy.compactMap { findButton(in: $0.contentView) }.first
    }
}

extension NSImage {
    /// Drawn in the label color at draw time, so it follows the menu bar's light or dark look.
    static func menuBarStatus(_ state: MenuBarState, dimmed: Bool) -> NSImage {
        let height: CGFloat = 18
        let diameter: CGFloat = 14
        let image = NSImage(size: NSSize(width: diameter + 2, height: height), flipped: false) { _ in
            NSGraphicsContext.current?.cgContext.setAlpha(dimmed ? 0.35 : 1)
            let rect = NSRect(x: 2, y: (height - diameter) / 2 + 1, width: diameter - 2, height: diameter - 2)
            let center = NSPoint(x: rect.midX, y: rect.midY)
            let track = NSBezierPath(ovalIn: rect)
            track.lineWidth = 2
            func arc(_ fraction: Double, color: NSColor = .labelColor) {
                let path = NSBezierPath()
                path.appendArc(withCenter: center, radius: rect.width / 2, startAngle: 90,
                               endAngle: 90 - 360 * CGFloat(min(1, max(0, fraction))), clockwise: true)
                path.lineWidth = 2
                path.lineCapStyle = .round
                color.setStroke()
                path.stroke()
            }
            switch state {
            case .waiting:
                track.setLineDash([2, 2.2], count: 2, phase: 0)
                NSColor.labelColor.setStroke()
                track.stroke()
            case .nudge:
                NSColor.systemOrange.withAlphaComponent(0.3).setStroke()
                track.stroke()
                arc(0.75, color: .systemOrange)
            case .ok(let lowBattery):
                NSColor.labelColor.withAlphaComponent(0.3).setStroke()
                track.stroke()
                arc(0.75)
                if lowBattery {
                    NSColor.systemOrange.setFill()
                    NSBezierPath(ovalIn: NSRect(x: rect.maxX - 2.5, y: rect.minY - 1.5, width: 5, height: 5)).fill()
                }
            case .timedBreak(let progress):
                NSColor.systemTeal.withAlphaComponent(0.3).setStroke()
                track.stroke()
                arc(progress, color: .systemTeal)
            }
            return true
        }
        image.isTemplate = state == .waiting || state == .ok(lowBattery: false)
        return image
    }
}
