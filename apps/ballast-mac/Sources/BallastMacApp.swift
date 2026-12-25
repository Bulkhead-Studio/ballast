// BallastMacApp — A single accessory scene, with no Dock or document windows.
// INVARIANT: MCP and the receiver live for the process lifetime, independent of the popover.
// WHY: Closing the popover must not interrupt the next command or phone delivery.
import SwiftUI
import AppKit

@main
struct BallastMacApp: App {
    @NSApplicationDelegateAdaptor(BallastDelegate.self) private var delegate
    private var model: RippleModel { delegate.model }

    var body: some Scene {
        MenuBarExtra {
            RippleView(model: model)
        } label: {
            Image(nsImage: model.paused ? MenuMark.paused : MenuMark.water)
                .accessibilityLabel(model.paused ? "Ballast, access paused" : "Ballast")
                .accessibilityIdentifier("ripple.menu")
        }
        .menuBarExtraStyle(.window)
    }
}

@MainActor
final class BallastDelegate: NSObject, NSApplicationDelegate {
    let model: RippleModel = {
        #if DEBUG
        let isolated = ProcessInfo.processInfo.arguments.contains("-RippleFixture") ||
            ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        return RippleModel(fixture: isolated)
        #else
        return RippleModel()
        #endif
    }()

    func applicationDidFinishLaunching(_ notification: Notification) { model.start() }
    func applicationDidBecomeActive(_ notification: Notification) {
        model.refreshLoginStatus()
        Task { await model.reload() }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        Task {
            await model.shutdown()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

@MainActor
enum MenuMark {
    static let paused = NSImage(systemSymbolName: "pause.circle", accessibilityDescription: "Ballast, access paused") ?? water
    static let water: NSImage = {
        let image = NSImage(size: NSSize(width: 20, height: 20), flipped: false) { _ in
            NSColor.black.set()
            let circle = NSBezierPath(ovalIn: CGRect(x: 1.6, y: 1.6, width: 16.8, height: 16.8))
            circle.lineWidth = 1.65
            circle.stroke()
            NSBezierPath(ovalIn: CGRect(x: 3.4, y: 3.4, width: 13.2, height: 13.2)).addClip()
            let water = NSBezierPath()
            water.move(to: .init(x: 2, y: 10))
            water.curve(to: .init(x: 18, y: 10), controlPoint1: .init(x: 9, y: 14), controlPoint2: .init(x: 11, y: 6))
            water.line(to: .init(x: 18, y: 0))
            water.line(to: .init(x: 2, y: 0))
            water.close()
            water.fill()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Ballast"
        return image
    }()
}
