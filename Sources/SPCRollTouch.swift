import SwiftUI
import UIKit

/// UIPanGestureRecognizer's translation can start after its dead zone.
/// Record the first and final touch positions so the displayed rows and the
/// saved edit both use the actual distance the finger travelled.
private final class SPCMeasuredPan: UIPanGestureRecognizer {
    private(set) var touchStart: CGPoint?
    private var lastTouch: CGPoint?

    var measuredDelta: CGPoint {
        guard let start = touchStart, let last = lastTouch else { return translation(in: view) }
        return CGPoint(x: last.x-start.x, y: last.y-start.y)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        if touchStart == nil, let touch = touches.first, let view {
            let point = touch.location(in:view)
            touchStart = point
            lastTouch = point
        }
        super.touchesBegan(touches,with:event)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        if let touch = touches.first, let view { lastTouch = touch.location(in:view) }
        super.touchesMoved(touches,with:event)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        if let touch = touches.first, let view { lastTouch = touch.location(in:view) }
        super.touchesEnded(touches,with:event)
    }

    override func reset() {
        super.reset()
        touchStart = nil
        lastTouch = nil
    }
}

/// Claim only drags that begin on the selected note. Ordinary list scrolling
/// keeps working elsewhere, including vertically over empty parts of the roll.
struct SPCRollTouch: UIViewRepresentable {
    let accepts: (CGPoint, SPCRollGrid.Axis) -> Bool
    let tapped: (CGPoint) -> Void
    let dragged: (SPCRollGrid.Axis, CGPoint, Bool) -> Void
    let cancelled: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        view.isAccessibilityElement = false
        let pan = SPCMeasuredPan(target: context.coordinator, action: #selector(Coordinator.pan(_:)))
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tap(_:)))
        tap.require(toFail: pan)
        view.addGestureRecognizer(pan)
        view.addGestureRecognizer(tap)
        return view
    }

    func updateUIView(_ view: UIView, context: Context) { context.coordinator.parent = self }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: SPCRollTouch
        private var axis: SPCRollGrid.Axis?
        init(parent: SPCRollTouch) { self.parent = parent }

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? SPCMeasuredPan, let view = pan.view else { return false }
            let velocity = pan.velocity(in: view)
            let delta = pan.translation(in: view)
            let p = pan.location(in: view)
            let start = pan.touchStart ?? CGPoint(x:p.x-delta.x,y:p.y-delta.y)
            guard let choice = SPCRollGrid.axis(x:Double(velocity.x),y:Double(velocity.y)),
                  parent.accepts(start,choice) else { axis=nil; return false }
            axis = choice
            return true
        }

        func gestureRecognizer(_ recognizer: UIGestureRecognizer,
                               shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            recognizer is UIPanGestureRecognizer && other is UIPanGestureRecognizer && other.view is UIScrollView
        }

        @objc func tap(_ recognizer: UITapGestureRecognizer) {
            if let view = recognizer.view, recognizer.state == .ended { parent.tapped(recognizer.location(in: view)) }
        }

        @objc func pan(_ recognizer: UIGestureRecognizer) {
            guard let pan = recognizer as? SPCMeasuredPan, let axis else { return }
            switch recognizer.state {
            case .began,.changed: parent.dragged(axis,pan.measuredDelta,false)
            case .ended:
                parent.dragged(axis,pan.measuredDelta,true)
                self.axis=nil
            case .cancelled,.failed:
                parent.cancelled()
                self.axis=nil
            default: break
            }
        }
    }
}
