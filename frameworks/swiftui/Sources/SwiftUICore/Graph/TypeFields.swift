import Foundation

// What the graph needs to know about a view type, found once per type.
// `Mirror` and failed conformance casts answer the same questions, but walk
// the runtime's tables on every call, and the graph asks for every view of
// every update.

/// The stored fields of struct and tuple types, by offset (the runtime
/// entry points `Mirror` itself uses).
package enum TypeFields {
    package struct Field {
        package let type: Any.Type
        package let offset: Int
    }

    package enum Kind { case structure, enumeration, optional, tuple, function, existential, object, other }

    package static func kind(of t: Any.Type) -> Kind {
        if t is AnyClass { return .object }
        // The metadata's first word (stable ABI).
        switch unsafeBitCast(t, to: UnsafeRawPointer.self).load(as: Int.self) {
        case 0x200: return .structure
        case 0x201: return .enumeration
        case 0x202: return .optional
        case 0x301: return .tuple
        case 0x302: return .function
        case 0x303: return .existential
        default: return .other
        }
    }

    /// The value a variable of protocol type `t` at `p` holds. In generic
    /// code `as Any` boxes the variable itself, so the box has to be read as
    /// what it is: a value buffer and type (as in `Any`), or one reference.
    package static func held(at p: UnsafeRawPointer, as t: Any.Type) -> Any {
        let flags = unsafeBitCast(t, to: UnsafeRawPointer.self).load(fromByteOffset: MemoryLayout<Int>.size, as: UInt32.self)
        let isError = (flags >> 24) & 0x3f == 1, holdsAnyValue = flags & 0x8000_0000 != 0
        if isError { return p.assumingMemoryBound(to: (any Error).self).pointee }
        if holdsAnyValue { return p.assumingMemoryBound(to: Any.self).pointee }
        return p.assumingMemoryBound(to: AnyObject.self).pointee
    }

    /// The fields in declaration order; nil when they cannot be read by
    /// offset (weak and unowned fields, a type with a mirror of its own
    /// unless `anyMirror`).
    package static func stored(in t: Any.Type, anyMirror: Bool = false) -> [Field]? {
        switch kind(of: t) {
        case .tuple:
            // Metadata: kind, element count, labels, then (type, offset) pairs.
            let m = unsafeBitCast(t, to: UnsafeRawPointer.self), word = MemoryLayout<Int>.size
            return (0..<m.load(fromByteOffset: word, as: Int.self)).map { i in
                let e = m + word * (3 + 2 * i)
                return Field(type: unsafeBitCast(e.load(as: UnsafeRawPointer.self), to: Any.Type.self),
                             offset: Int(e.load(fromByteOffset: word, as: UInt32.self)))
            }
        case .structure where anyMirror || !(t is any CustomReflectable.Type):
            var out: [Field] = []
            for i in 0..<fieldCount(t) {
                var m = FieldMetadata()
                let type = fieldType(t, index: i, fieldMetadata: &m)
                m.freeName?(m.name)
                guard m.isStrong, type != Void.self else { return nil }
                out.append(Field(type: type, offset: fieldOffset(t, index: i)))
            }
            return out
        default:
            return nil
        }
    }
}

/// The runtime's `_FieldReflectionMetadata`.
private struct FieldMetadata {
    var name: UnsafePointer<CChar>?
    var freeName: (@convention(c) (UnsafePointer<CChar>?) -> Void)?
    var isStrong = false
    var isVar = false
}

@_silgen_name("swift_reflectionMirror_recursiveCount")
private func fieldCount(_: Any.Type) -> Int
@_silgen_name("swift_reflectionMirror_recursiveChildMetadata")
private func fieldType(_: Any.Type, index: Int, fieldMetadata: UnsafeMutablePointer<FieldMetadata>) -> Any.Type
@_silgen_name("swift_reflectionMirror_recursiveChildOffset")
private func fieldOffset(_: Any.Type, index: Int) -> Int

/// `v` as a `P` (nil when it is a value of another type), without a cast.
@inline(__always)
private func exactly<P>(_ v: any View, _: P.Type) -> P? {
    func open<V: View>(_ v: V) -> P? {
        guard V.self == P.self else { return nil }
        return withUnsafePointer(to: v) { UnsafeRawPointer($0).assumingMemoryBound(to: P.self).pointee }
    }
    return open(v)
}

/// What a view type is.
@MainActor
package final class ViewTraits {
    package let type: Any.Type
    /// The primitive's hooks (nil for custom views).
    let primitive: PrimitiveHooks?
    /// Animatable with data to animate.
    let animates: Bool
    /// `TransactionRewriting`, `InsertionChaining`, `TransitionHosting`.
    let rewritesTransaction: Bool
    let chainsInsertion: Bool
    let hostsTransition: Bool
    /// Compares two values of the type as view inputs (made for the first
    /// update: most types of a new window are only created).
    private(set) lazy var inputsEqual = GraphComparison.inputComparison(of: type)

    /// Hit testing's answers about the type (`HitTesting.Traits`), which it
    /// asks of most views of the window for every move of the pointer.
    package var hitTesting: UInt8?

    private static var byType: [ObjectIdentifier: ViewTraits] = [:]

    package static func of(_ t: any View.Type) -> ViewTraits {
        if let known = byType[ObjectIdentifier(t)] { return known }
        let new = ViewTraits(t)
        byType[ObjectIdentifier(t)] = new
        return new
    }

    private init(_ t: any View.Type) {
        type = t
        primitive = t._primitiveHooks as! PrimitiveHooks?
        animates = t._isAnimatable
        let p = primitive?.traits ?? PrimitiveTraits()
        rewritesTransaction = p.rewritesTransaction
        chainsInsertion = p.chainsInsertion
        hostsTransition = p.hostsTransition
        // The protocols' own answers.
        assert((primitive != nil) == (t is any PrimitiveView.Type), "\(t)")
        assert(chainsInsertion == (t is any InsertionChaining.Type), "\(t)")
        assert(hostsTransition == (t is any TransitionHosting.Type), "\(t)")
    }
}

/// How a primitive view passes on insertions and transactions.
package struct PrimitiveTraits {
    /// `InsertionChaining`.
    package var chainsInsertion = false
    /// `TransactionRewriting`, with something to rewrite.
    package var rewritesTransaction = false
    /// `TransitionHosting`.
    package var hostsTransition = false
}

/// `PrimitiveView`'s requirements for a value whose type is known.
@MainActor
class PrimitiveHooks {
    static func of<P: PrimitiveView>(_: P.Type) -> PrimitiveHooks { Hooks<P>() }
    var traits: PrimitiveTraits { PrimitiveTraits() }
    func makeChildren(_ v: any View, old: (any View)?, node: ViewNode, transaction: Transaction) { fatalError("abstract") }
    func refresh(_ v: any View, node: ViewNode, environmentChanged: Bool, transaction: Transaction) { fatalError("abstract") }
    func lower(_ v: any View, node: ViewNode) -> [LayoutNode] { fatalError("abstract") }
    func preferences(_ v: any View, node: ViewNode) -> PreferenceValues { fatalError("abstract") }
    func removed(_ v: any View, node: ViewNode) { fatalError("abstract") }
}

private final class Hooks<P: PrimitiveView>: PrimitiveHooks {
    override var traits: PrimitiveTraits { P._traits }
    override func makeChildren(_ v: any View, old: (any View)?, node: ViewNode, transaction: Transaction) {
        exactly(v, P.self)!._makeChildren(node: node, old: old.flatMap { exactly($0, P.self) }, transaction: transaction)
    }
    override func refresh(_ v: any View, node: ViewNode, environmentChanged: Bool, transaction: Transaction) {
        exactly(v, P.self)!._refresh(node: node, environmentChanged: environmentChanged, transaction: transaction)
    }
    override func lower(_ v: any View, node: ViewNode) -> [LayoutNode] { exactly(v, P.self)!._lower(node: node) }
    override func preferences(_ v: any View, node: ViewNode) -> PreferenceValues { exactly(v, P.self)!._preferences(node: node) }
    override func removed(_ v: any View, node: ViewNode) { exactly(v, P.self)!._removed(node: node) }
}

/// What a modifier type is.
@MainActor
final class ModifierTraits {
    let hooks: ModifierHooks?
    let animates: Bool
    let rewritesTransaction: Bool
    let hostsTransition: Bool
    var isPrimitive: Bool { hooks != nil }

    private static var byType: [ObjectIdentifier: ModifierTraits] = [:]

    static func of(_ t: any ViewModifier.Type) -> ModifierTraits {
        if let known = byType[ObjectIdentifier(t)] { return known }
        let new = ModifierTraits(t)
        byType[ObjectIdentifier(t)] = new
        return new
    }

    private init(_ t: any ViewModifier.Type) {
        hooks = t._modifierHooks as! ModifierHooks?
        animates = t._isAnimatableModifier
        rewritesTransaction = hooks?.rewritesTransaction ?? false
        hostsTransition = hooks == nil && t is any TransitionModifierProtocol.Type
        assert((hooks != nil) == (t is any PrimitiveModifier.Type), "\(t)")
    }
}

/// `PrimitiveModifier`'s requirements for a pointer to a value whose type is
/// known.
@MainActor
class ModifierHooks {
    static func of<M: PrimitiveModifier>(_: M.Type) -> ModifierHooks { ModifierHooksOf<M>() }
    var rewritesTransaction: Bool { false }
    func lower(_ m: UnsafeRawPointer, _ content: [LayoutNode], secondary: () -> [LayoutNode], node: ViewNode) -> [LayoutNode] { fatalError("abstract") }
    func preferences(_ m: UnsafeRawPointer, _ content: PreferenceValues, secondary: PreferenceValues?, node: ViewNode) -> PreferenceValues { fatalError("abstract") }
    func removed(_ m: UnsafeRawPointer, node: ViewNode) { fatalError("abstract") }
}

private final class ModifierHooksOf<M: PrimitiveModifier>: ModifierHooks {
    override var rewritesTransaction: Bool { M._rewritesTransaction }
    override func lower(_ m: UnsafeRawPointer, _ content: [LayoutNode], secondary: () -> [LayoutNode], node: ViewNode) -> [LayoutNode] {
        m.assumingMemoryBound(to: M.self).pointee._lower(content, secondary: secondary, node: node)
    }
    override func preferences(_ m: UnsafeRawPointer, _ content: PreferenceValues, secondary: PreferenceValues?, node: ViewNode) -> PreferenceValues {
        m.assumingMemoryBound(to: M.self).pointee._preferences(content, secondary: secondary, node: node)
    }
    override func removed(_ m: UnsafeRawPointer, node: ViewNode) { m.assumingMemoryBound(to: M.self).pointee._removed(node: node) }
}

/// The views in a `TupleView`'s value.
@MainActor
enum TupleElements {
    private static var byType: [ObjectIdentifier: [(UnsafeRawPointer) -> any View]] = [:]

    static func views<T>(of value: T) -> [any View] {
        let key = ObjectIdentifier(T.self)
        let loads: [(UnsafeRawPointer) -> any View]
        if let known = byType[key] {
            loads = known
        } else {
            func load<V: View>(_: V.Type, _ offset: Int) -> (UnsafeRawPointer) -> any View {
                { ($0 + offset).assumingMemoryBound(to: V.self).pointee }
            }
            let fields = TypeFields.kind(of: T.self) == .tuple ? TypeFields.stored(in: T.self) ?? [] : []
            loads = fields.map { f in
                guard let v = f.type as? any View.Type else { fatalError("TupleView element \(f.type) is not a View") }
                return load(v, f.offset)
            }
            byType[key] = loads
        }
        if loads.isEmpty { return Mirror(reflecting: value).children.compactMap { $0.value as? any View } }
        return withUnsafePointer(to: value) { p in loads.map { $0(UnsafeRawPointer(p)) } }
    }
}
