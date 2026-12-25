import Foundation
#if OPENVIEWS_RENAMED
import OpenViewsCore
#else
import SwiftUICore
#endif

// Hover (pointer devices): a view is hovered while it is on the hit chain
// under a pointer that is not pressed. `onHover` reports entering and
// leaving; `onContinuousHover` reports every position, then `.ended`.

/// The phase of a continuous hover.
public enum HoverPhase: Equatable, Sendable {
    case active(CGPoint)
    case ended
}

final class HoverState: HoverHandling {
    var onHover: ((Bool) -> Void)?
    var onContinuous: ((HoverPhase) -> Void)?
    var global = false
    private var inside = false

    func hover(location: CGPoint?, frame: CGRect) {
        if let l = location {
            if !inside {
                inside = true
                onHover?(true)
            }
            onContinuous?(.active(global ? CGPoint(x: l.x + frame.minX, y: l.y + frame.minY) : l))
        } else if inside {
            inside = false
            onHover?(false)
            onContinuous?(.ended)
        }
    }
}

struct HoverModifier: PrimitiveModifier {
    let onHover: ((Bool) -> Void)?
    let onContinuous: ((HoverPhase) -> Void)?
    let global: Bool

    private func apply(_ s: HoverState) {
        s.onHover = onHover
        s.onContinuous = onContinuous
        s.global = global
    }

    func _inserted(node: ViewNode) {
        let s = HoverState()
        apply(s)
        node.primitiveState = s
    }

    func _updated(old: HoverModifier, node: ViewNode) {
        if let s = node.primitiveState as? HoverState { apply(s) }
    }
}

/// Whether the pointer is over a `hoverFill`: a change draws the window again
/// from its last layout, no view is updated.
final class HoverFillState: HoverHandling {
    private weak var node: ViewNode?
    private(set) var inside = false

    init(node: ViewNode) { self.node = node }

    func hover(location: CGPoint?, frame: CGRect) {
        guard inside != (location != nil) else { return }
        inside.toggle()
        guard let node else { return }
        for n in node.lastLowered { n.discardDrawing() }
        node.environment._windowServices?.requestDisplay()
    }
}

struct HoverFillModifier: PrimitiveModifier {
    let hovered: Color?
    let otherwise: Color?
    let path: (CGSize) -> Path

    func _inserted(node: ViewNode) { node.primitiveState = HoverFillState(node: node) }

    func _lower(_ content: [LayoutNode], secondary: () -> [LayoutNode], node: ViewNode) -> [LayoutNode] {
        let state = node.primitiveState as? HoverFillState, env = node.environment
        return content.map { c in
            let n = LayoutNode(RenderEffectBehavior(), children: [c])
            n.draw = { rec, size in
                guard let color = state?.inside == true && env.isEnabled ? hovered : otherwise else { return }
                shapeDraw(shape: path(size), style: color, mode: .fill(FillStyle()), environment: env)(&rec, size)
            }
            return n
        }
    }
}

extension View {
    /// Fills `path` (made for the view's size) below the view: with
    /// `hovered` while the pointer is over the enabled view, else with
    /// `otherwise`. Unlike a background that depends on `onHover` state, a
    /// change costs a frame's drawing, no body and no layout.
    public func hoverFill(_ hovered: Color?, otherwise: Color? = nil, path: @escaping (CGSize) -> Path) -> some View {
        modifier(HoverFillModifier(hovered: hovered, otherwise: otherwise, path: path))
    }

    /// Calls `action` with true when the pointer enters the view, false when
    /// it leaves.
    public func onHover(perform action: @escaping (Bool) -> Void) -> some View {
        modifier(HoverModifier(onHover: action, onContinuous: nil, global: false))
    }

    /// Calls `action` with the pointer's position while it is over the view.
    public func onContinuousHover(coordinateSpace: CoordinateSpace = .local,
                                  perform action: @escaping (HoverPhase) -> Void) -> some View {
        modifier(HoverModifier(onHover: nil, onContinuous: action, global: coordinateSpace != .local))
    }
}
