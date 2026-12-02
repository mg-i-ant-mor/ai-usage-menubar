import AppKit
import SwiftUI

/// A track with two handles selecting a part of 0...1: drag a handle to
/// resize the selection, drag between them to move it.
struct TimeRangeSlider: View {
    @Binding var range: ClosedRange<Double>
    var minimumSpan = 0.02

    @State private var dragStart: ClosedRange<Double>?

    private static let height: CGFloat = 22
    private static let handleWidth: CGFloat = 14
    private static let step = 0.05

    var body: some View {
        GeometryReader { geometry in
            let width = max(geometry.size.width, 1)
            let start = range.lowerBound * width
            let span = max((range.upperBound - range.lowerBound) * width, Self.handleWidth * 2)

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(.quaternary)

                Capsule()
                    .fill(.secondary.opacity(0.55))
                    .frame(width: span)
                    .offset(x: min(start, width - span))
                    .gesture(drag(width: width) { start, delta in
                        let length = start.upperBound - start.lowerBound
                        let lower = min(max(start.lowerBound + delta, 0), 1 - length)
                        return lower...(lower + length)
                    })
                    .accessibilityHidden(true)

                handle(at: start, isLower: true, width: width)
                handle(at: min(start, width - span) + span - Self.handleWidth, isLower: false, width: width)
            }
        }
        .frame(height: Self.height)
    }

    private func handle(at x: CGFloat, isLower: Bool, width: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 1.5)
            .fill(.white)
            .frame(width: 3, height: Self.height - 8)
            .frame(width: Self.handleWidth, height: Self.height)
            .contentShape(Rectangle())
            .offset(x: x)
            .gesture(drag(width: width) { start, delta in
                isLower
                    ? min(max(start.lowerBound + delta, 0), start.upperBound - minimumSpan)...start.upperBound
                    : start.lowerBound...max(min(start.upperBound + delta, 1), start.lowerBound + minimumSpan)
            })
            .accessibilityElement()
            .accessibilityLabel(isLower ? "Range start" : "Range end")
            .accessibilityValue("\(Int(((isLower ? range.lowerBound : range.upperBound) * 100).rounded())) percent")
            .accessibilityAdjustableAction { direction in
                let delta = direction == .increment ? Self.step : -Self.step
                range = isLower
                    ? min(max(range.lowerBound + delta, 0), range.upperBound - minimumSpan)...range.upperBound
                    : range.lowerBound...max(min(range.upperBound + delta, 1), range.lowerBound + minimumSpan)
            }
    }

    private func drag(
        width: CGFloat,
        update: @escaping (ClosedRange<Double>, Double) -> ClosedRange<Double>
    ) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                let start = dragStart ?? range
                dragStart = start
                range = update(start, value.translation.width / width)
            }
            .onEnded { _ in dragStart = nil }
    }
}

extension ClosedRange where Bound == Double {
    /// Scales the range by `factor` around `anchor` (a point in 0...1),
    /// keeping it within 0...1 and at least `minimumSpan` wide.
    func zoomed(by factor: Double, around anchor: Double, minimumSpan: Double = 0.02) -> Self {
        let span = upperBound - lowerBound
        let newSpan = Swift.min(Swift.max(span * factor, minimumSpan), 1)
        let position = span > 0 ? (anchor - lowerBound) / span : 0.5
        let lower = Swift.min(Swift.max(anchor - position * newSpan, 0), 1 - newSpan)
        return lower...(lower + newSpan)
    }

    /// Moves the range by `delta` without changing its width or leaving 0...1.
    func panned(by delta: Double) -> Self {
        let span = upperBound - lowerBound
        let lower = Swift.min(Swift.max(lowerBound + delta, 0), 1 - span)
        return lower...(lower + span)
    }
}

/// Calls `action` for scroll-wheel events over the view it is the background
/// of, with the pointer's x in the view. Returning true consumes the event;
/// false lets it scroll the page as usual.
struct ScrollWheelReader: NSViewRepresentable {
    let action: (NSEvent, CGFloat, CGFloat) -> Bool

    func makeNSView(context: Context) -> ReaderView {
        ReaderView()
    }

    func updateNSView(_ view: ReaderView, context: Context) {
        view.action = action
    }

    final class ReaderView: NSView {
        var action: ((NSEvent, CGFloat, CGFloat) -> Bool)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self, event.window === self.window else { return event }
                let point = self.convert(event.locationInWindow, from: nil)
                guard self.bounds.contains(point),
                      self.action?(event, point.x, self.bounds.width) == true else { return event }
                return nil
            }
        }

        // Clicks and drags go to the SwiftUI view on top.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

extension NSEvent {
    /// Zoom factor for a vertical scroll: below 1 zooms in.
    var zoomFactor: Double {
        exp(-scrollingDeltaY * (hasPreciseScrollingDeltas ? 0.01 : 0.1))
    }

    /// Horizontal scroll in points, for panning.
    var panPoints: Double {
        -scrollingDeltaX * (hasPreciseScrollingDeltas ? 1 : 10)
    }
}
