import SwiftUI
import UIKit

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
        let pan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.pan(_:)))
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
            guard let pan = recognizer as? UIPanGestureRecognizer, let view = pan.view else { return false }
            let velocity = pan.velocity(in: view)
            let delta = pan.translation(in: view)
            let p = pan.location(in: view)
            let start = CGPoint(x:p.x-delta.x,y:p.y-delta.y)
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

        @objc func pan(_ recognizer: UIPanGestureRecognizer) {
            guard let view = recognizer.view, let axis else { return }
            switch recognizer.state {
            case .began,.changed: parent.dragged(axis,recognizer.translation(in:view),false)
            case .ended:
                parent.dragged(axis,recognizer.translation(in:view),true)
                self.axis=nil
            case .cancelled,.failed:
                parent.cancelled()
                self.axis=nil
            default: break
            }
        }
    }
}
