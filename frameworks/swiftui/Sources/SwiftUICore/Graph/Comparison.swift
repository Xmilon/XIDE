import Foundation

// Input comparison (03-architecture.md §4.2 rules 1–2; 09-open-design.md
// §3.2): when a parent re-creates a child's value, the child's body runs only
// if one of its stored inputs differs. Inputs are compared field by field:
// plain values by value, class references by identity, closures never equal.
// A view type's own `==` is *not* consulted for its fields' combination (the
// measured `.equatable()` case of 03 §4.1); `EquatableView` decides when it is.

/// A stored property kind that knows how it compares as a view input
/// (property wrappers whose value lives in the graph, bindings, …).
package protocol GraphInputComparable {
    func _isGraphInputEqual(to other: Any) -> Bool
}

package enum GraphComparison {
    /// Compares two values of one type, given their addresses.
    package typealias Comparison = (UnsafeRawPointer, UnsafeRawPointer) -> Bool

    /// Field-by-field comparison of two view (or modifier) values of the same
    /// type. The value's own `Equatable` conformance is not used at this
    /// level; each field is compared with `valuesEqual`.
    package static func fieldsEqual(_ a: Any, _ b: Any) -> Bool {
        let a = flat(a), b = flat(b)
        guard ObjectIdentifier(type(of: a)) == ObjectIdentifier(type(of: b)) else { return false }
        return compare(a, b, inputComparison(of: type(of: a)))
    }

    /// `v` without the box of a protocol type around it (see `TypeFields.held`).
    private static func flat(_ v: Any) -> Any {
        func open<T>(_ x: T) -> Any {
            guard TypeFields.kind(of: T.self) == .existential else { return v }
            return flat(withUnsafePointer(to: x) { TypeFields.held(at: $0, as: T.self) })
        }
        return _openExistential(v, do: open)
    }

    /// Comparison of two arbitrary values: graph-aware wrappers first, then
    /// closures (never equal), class instances (identity), `Equatable`
    /// values (`==`), and finally a structural comparison of stored fields.
    package static func valuesEqual(_ a: Any, _ b: Any) -> Bool {
        let a = flat(a), b = flat(b)
        guard ObjectIdentifier(type(of: a)) == ObjectIdentifier(type(of: b)) else { return false }
        return compare(a, b, comparison(of: type(of: a)))
    }

    /// Runs `c` on two values of the type it was made for.
    package static func compare(_ a: Any, _ b: Any, _ c: Comparison) -> Bool {
        func first<T>(_ x: T) -> Bool {
            func second<U>(_ y: U) -> Bool {
                withUnsafePointer(to: x) { px in withUnsafePointer(to: y) { py in c(px, py) } }
            }
            return _openExistential(b, do: second)
        }
        return _openExistential(a, do: first)
    }

    // MARK: Comparisons by type

    // Made once per type: how the type compares does not change. Kept for
    // the main thread only (the graph's); others make their own.
    nonisolated(unsafe) private static var byType: [ObjectIdentifier: Comparison] = [:]
    nonisolated(unsafe) private static var inputsByType: [ObjectIdentifier: Comparison] = [:]

    /// `fieldsEqual` for values of type `t`.
    package static func inputComparison(of t: Any.Type) -> Comparison {
        let isMain = MainActorCheck.isCurrent
        if isMain, let c = inputsByType[ObjectIdentifier(t)] { return c }
        let c: Comparison
        if let g = t as? any GraphInputComparable.Type {
            c = graphInputs(g)
        } else if let fields = fieldComparison(t) {
            c = fields
        } else {
            c = loaded(t) { a, b in
                let ma = Mirror(reflecting: a), mb = Mirror(reflecting: b)
                if ma.displayStyle == .class { return identical(a, b) }
                return childrenEqual(ma, mb)
            }
        }
        if isMain { inputsByType[ObjectIdentifier(t)] = c }
        return c
    }

    /// `valuesEqual` for values of type `t`.
    static func comparison(of t: Any.Type) -> Comparison {
        let isMain = MainActorCheck.isCurrent
        if isMain, let c = byType[ObjectIdentifier(t)] { return c }
        let c = makeComparison(t)
        if isMain { byType[ObjectIdentifier(t)] = c }
        return c
    }

    private static func makeComparison(_ t: Any.Type) -> Comparison {
        if let g = t as? any GraphInputComparable.Type { return graphInputs(g) }
        let kind = TypeFields.kind(of: t)
        if kind == .object, !(t is any CustomReflectable.Type) {
            return { $0.load(as: UnsafeRawPointer.self) == $1.load(as: UnsafeRawPointer.self) }
        }
        if kind == .function { return { _, _ in false } }
        // A value of a protocol type compares as the type it holds.
        if kind == .existential { return { valuesEqual(TypeFields.held(at: $0, as: t), TypeFields.held(at: $1, as: t)) } }
        if kind != .object, let e = t as? any Equatable.Type { return equatable(e) }
        if let o = t as? any OptionalInput.Type { return o._comparison() }
        return fieldComparison(t) ?? loaded(t) { mirroredEqual($0, $1) }
    }

    private static func graphInputs<G: GraphInputComparable>(_: G.Type) -> Comparison {
        { $0.assumingMemoryBound(to: G.self).pointee._isGraphInputEqual(to: $1.assumingMemoryBound(to: G.self).pointee) }
    }

    private static func equatable<E: Equatable>(_: E.Type) -> Comparison {
        { $0.assumingMemoryBound(to: E.self).pointee == $1.assumingMemoryBound(to: E.self).pointee }
    }

    private static func fieldComparison(_ t: Any.Type) -> Comparison? {
        guard let fields = TypeFields.stored(in: t) else { return nil }
        let parts = fields.map { (offset: $0.offset, equal: comparison(of: $0.type)) }
        return { a, b in
            for p in parts where !p.equal(a + p.offset, b + p.offset) { return false }
            return true
        }
    }

    private static func loaded(_ t: Any.Type, _ equal: @escaping (Any, Any) -> Bool) -> Comparison {
        func open<T>(_: T.Type) -> Comparison {
            { equal($0.assumingMemoryBound(to: T.self).pointee as Any, $1.assumingMemoryBound(to: T.self).pointee as Any) }
        }
        return _openExistential(t, do: open)
    }

    // MARK: Values without a comparison by type (enums, custom mirrors, weak fields)

    private static func mirroredEqual(_ a: Any, _ b: Any) -> Bool {
        let ma = Mirror(reflecting: a), mb = Mirror(reflecting: b)
        switch ma.displayStyle {
        case .class?:
            return identical(a, b)
        case .struct?, .tuple?, .collection?:
            return childrenEqual(ma, mb)
        case .enum?:
            if ma.children.isEmpty && mb.children.isEmpty { return String(describing: a) == String(describing: b) }
            return childrenEqual(ma, mb)
        default:
            return false
        }
    }

    private static func childrenEqual(_ ma: Mirror, _ mb: Mirror) -> Bool {
        guard ma.children.count == mb.children.count else { return false }
        for (x, y) in zip(ma.children, mb.children) {
            guard x.label == y.label, valuesEqual(x.value, y.value) else { return false }
        }
        return true
    }

    private static func identical(_ a: Any, _ b: Any) -> Bool {
        (a as AnyObject) === (b as AnyObject)
    }
}

/// `Optional` seen without its wrapped type.
private protocol OptionalInput {
    static func _comparison() -> GraphComparison.Comparison
}

extension Optional: OptionalInput {
    fileprivate static func _comparison() -> GraphComparison.Comparison {
        let wrapped = GraphComparison.comparison(of: Wrapped.self)
        return { a, b in
            switch (a.assumingMemoryBound(to: Self.self).pointee, b.assumingMemoryBound(to: Self.self).pointee) {
            case (nil, nil): return true
            case (let x?, let y?): return withUnsafePointer(to: x) { px in withUnsafePointer(to: y) { py in wrapped(px, py) } }
            default: return false
            }
        }
    }
}
