import Foundation

// State storage (03-architecture.md §2–§4). A `@State` property's value
// lives in the graph, keyed by the view's identity: the struct a parent
// creates carries only the initial value (its initial-value expression runs
// every time the struct is created; the value is discarded once the identity
// has storage). Before a body runs, the runtime installs every dynamic
// property of the view value into the node's slots.

/// A stored property whose value the graph manages (`State`,
/// `Environment`, …). The runtime calls `update()` before each body
/// evaluation.
public protocol DynamicProperty {
    mutating func update()
}

extension DynamicProperty {
    public mutating func update() {}
}

/// A dynamic property the graph installs into a node slot.
@MainActor
package protocol GraphDynamicProperty {
    func _install(in node: ViewNode, slot: Int)
}

@MainActor
package enum DynamicPropertyInstaller {
    /// Installs the dynamic properties among the stored fields of `value`
    /// (and of nested `DynamicProperty` structs), numbering slots in field
    /// order.
    package static func install(_ value: Any, in node: ViewNode) {
        var slot = 0
        func open<T>(_ v: T) {
            let steps = steps(of: T.self)
            if steps.isEmpty { return }
            withUnsafePointer(to: v) { p in
                for s in steps { s(UnsafeRawPointer(p), node, &slot) }
            }
        }
        _openExistential(value, do: open)
    }

    /// One dynamic property of a value at an address.
    private typealias Step = (UnsafeRawPointer, ViewNode, inout Int) -> Void
    private static var byType: [ObjectIdentifier: [Step]] = [:]

    /// The dynamic properties of a type, found once (most views have none or
    /// a few among many fields).
    private static func steps(of t: Any.Type) -> [Step] {
        if let known = byType[ObjectIdentifier(t)] { return known }
        let steps: [Step]
        if let fields = TypeFields.stored(in: t, anyMirror: true) {
            steps = fields.compactMap { f in
                step(f.type).map { s in { p, node, slot in s(p + f.offset, node, &slot) } }
            }
        } else {
            steps = [loaded(t) { walk($0, $1, &$2, depth: 0) }]
        }
        byType[ObjectIdentifier(t)] = steps
        return steps
    }

    private static func step(_ t: Any.Type) -> Step? {
        func property<G: GraphDynamicProperty>(_: G.Type) -> Step {
            { p, node, slot in
                p.assumingMemoryBound(to: G.self).pointee._install(in: node, slot: slot)
                slot += 1
            }
        }
        func nested<D: DynamicProperty>(_: D.Type) -> Step {
            let inner = steps(of: D.self)
            return { p, node, slot in
                for s in inner { s(p, node, &slot) }
                callUpdate(p.assumingMemoryBound(to: D.self).pointee)
            }
        }
        let kind = TypeFields.kind(of: t)
        if kind == .function || kind == .tuple { return nil }
        if let g = t as? any GraphDynamicProperty.Type { return property(g) }
        if let d = t as? any DynamicProperty.Type { return nested(d) }
        // What these hold is known only from the value.
        guard kind == .existential || kind == .optional else { return nil }
        return loaded(t) { visit($0, $1, &$2, depth: 0) }
    }

    private static func loaded(_ t: Any.Type, _ body: @escaping (Any, ViewNode, inout Int) -> Void) -> Step {
        func open<T>(_: T.Type) -> Step {
            { body($0.assumingMemoryBound(to: T.self).pointee as Any, $1, &$2) }
        }
        return _openExistential(t, do: open)
    }

    private static func walk(_ value: Any, _ node: ViewNode, _ slot: inout Int, depth: Int) {
        for child in Mirror(reflecting: value).children { visit(child.value, node, &slot, depth: depth) }
    }

    private static func visit(_ value: Any, _ node: ViewNode, _ slot: inout Int, depth: Int) {
        if let p = value as? any GraphDynamicProperty {
            p._install(in: node, slot: slot)
            slot += 1
        } else if depth < 8, let d = value as? any DynamicProperty {
            walk(d, node, &slot, depth: depth + 1)
            callUpdate(d)
        }
    }

    private static func callUpdate<D: DynamicProperty>(_ d: D) {
        var copy = d
        copy.update()
    }
}

/// A value cell in the graph that bodies can depend on.
package final class StateLocation<Value>: DependencySource, @unchecked Sendable {
    package private(set) var value: Value
    /// Runs after a change (R13: a `FocusState` write schedules an update
    /// even when no body read it, so programmatic focus is applied).
    package var onChange: (@MainActor () -> Void)?

    package init(_ value: Value) { self.value = value }

    /// Reads the value and records the dependency of the body being evaluated.
    package func read() -> Value {
        DependencyTracker.recordRead(self)
        return value
    }

    /// Writes from any thread; writes off the main thread are applied on it.
    /// Writing a value equal to the current one schedules nothing (03 §4.2
    /// rule 4).
    package func write(_ newValue: Value, transaction: Transaction?) {
        if MainActorCheck.isCurrent {
            let box = UncheckedBox((newValue, transaction ?? Transaction._current))
            MainActor.assumeIsolated { apply(box.value.0, box.value.1) }
        } else {
            let box = UncheckedBox(newValue)
            Task { @MainActor in self.apply(box.value, Transaction()) }
        }
    }

    @MainActor private func apply(_ newValue: Value, _ tx: Transaction) {
        let same = GraphComparison.valuesEqual(value, newValue)
        value = newValue
        if !same {
            invalidateDependents(transaction: tx)
            onChange?()
        }
    }
}

package final class UncheckedBox<T>: @unchecked Sendable {
    package let value: T
    package init(_ value: T) { self.value = value }
}

/// The reference part of a `State` value: the initial value, and the graph
/// location once installed.
package final class StateBox<Value>: @unchecked Sendable {
    package let initial: Value
    package var location: StateLocation<Value>?

    package init(_ initial: Value) { self.initial = initial }
}

/// A value owned by the view identity.
@propertyWrapper
public struct State<Value>: DynamicProperty {
    package let box: StateBox<Value>

    public init(wrappedValue value: Value) { box = StateBox(value) }
    public init(initialValue value: Value) { box = StateBox(value) }

    public var wrappedValue: Value {
        get { box.location?.read() ?? box.initial }
        nonmutating set { box.location?.write(newValue, transaction: nil) }
    }

    /// A binding to the stored value. Outside an installed view it is a
    /// constant binding to the initial value.
    public var projectedValue: Binding<Value> {
        guard let loc = box.location else { return .constant(box.initial) }
        return Binding(location: loc)
    }
}

extension State where Value: ExpressibleByNilLiteral {
    public init() { self.init(wrappedValue: nil) }
}

extension State: @unchecked Sendable {}

extension State: GraphDynamicProperty {
    package func _install(in node: ViewNode, slot: Int) {
        if let loc = node.slots[slot] as? StateLocation<Value> {
            box.location = loc
        } else {
            let loc = StateLocation(box.initial)
            node.slots[slot] = loc
            box.location = loc
        }
    }
}

extension State: GraphInputComparable {
    /// State belongs to the identity, not to the value the parent creates.
    package func _isGraphInputEqual(to other: Any) -> Bool { true }
}

// MARK: - Namespace

/// A stable identity for matched effects, unique per view identity.
@propertyWrapper
public struct Namespace: DynamicProperty, Sendable {
    public struct ID: Hashable, Sendable {
        public let id: Int
    }

    package let box = NamespaceBox()

    public init() {}

    public var wrappedValue: Namespace.ID {
        if let id = box.id { return ID(id: id) }
        return ID(id: NamespaceBox.next())
    }
}

package final class NamespaceBox: @unchecked Sendable {
    package var id: Int?
    nonisolated(unsafe) private static var counter = 0
    private static let lock = NSLock()
    package static func next() -> Int {
        lock.lock(); defer { lock.unlock() }
        counter += 1
        return counter
    }
    package init() {}
}

private final class NamespaceSlot {
    let id = NamespaceBox.next()
}

extension Namespace: GraphDynamicProperty {
    package func _install(in node: ViewNode, slot: Int) {
        let s = (node.slots[slot] as? NamespaceSlot) ?? NamespaceSlot()
        node.slots[slot] = s
        box.id = s.id
    }
}

extension Namespace: GraphInputComparable {
    package func _isGraphInputEqual(to other: Any) -> Bool { true }
}
