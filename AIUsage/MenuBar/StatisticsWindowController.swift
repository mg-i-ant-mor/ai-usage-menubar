import AppKit
import SwiftUI

/// Keeps the one Statistics window; `show()` reloads it and brings it to front.
@MainActor
final class StatisticsWindowController {
    private static let frameName = "UsageStatistics"

    private let store: UsageStore
    private var window: NSWindow?
    private var model: StatisticsModel?

    init(store: UsageStore) {
        self.store = store
    }

    func show() {
        guard let history = store.usageHistory else { return }
        let model = self.model ?? StatisticsModel(history: history)
        self.model = model

        let window = self.window ?? makeWindow(model: model)
        self.window = window
        Task { await model.reload() }

        // An LSUIElement app has to activate itself for its window to come forward.
        NSApplication.shared.activate()
        window.makeKeyAndOrderFront(nil)
    }

    private func makeWindow(model: StatisticsModel) -> NSWindow {
        let hostingController = NSHostingController(
            rootView: StatisticsView(model: model, store: store)
        )
        hostingController.sizingOptions = [.minSize]
        let window = NSWindow(contentViewController: hostingController)
        window.title = "Usage Statistics"
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.isReleasedWhenClosed = false
        if !window.setFrameUsingName(Self.frameName) {
            window.setContentSize(NSSize(width: 760, height: 680))
            window.center()
        }
        window.setFrameAutosaveName(Self.frameName)
        return window
    }
}
