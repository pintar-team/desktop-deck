import Foundation

public enum VNCEvent: Equatable, Sendable {
    case pointer(Int, Int, Int), key(UInt32, Bool), quality(Int, Int), resize(Int, Int)
    case refresh(Int), cancelResize, clipboard(String)
}

/// A keysym stays down until its last source releases it. A physical key keeps
/// the symbol chosen at key-down even when the keyboard layout changes.
public struct RemoteKeys {
    private var bindings: [UInt16: [UInt32]] = [:]
    private var commandBindings = Set<UInt16>()
    private var physical = Set<UInt32>()
    public private(set) var held = Set<UInt32>()
    private var automation = Set<UInt32>()
    public init() {}

    public var humanActive: Bool { !bindings.isEmpty || !physical.isEmpty || !held.isEmpty }
    public var pressed: Set<UInt32> {
        physical.union(held).union(automation).union(bindings.values.joined())
    }
    public func hasBinding(_ code: UInt16) -> Bool { bindings[code] != nil }

    public mutating func down(_ code: UInt16, symbols: [UInt32], repeatKey: Bool) -> [VNCEvent] {
        if let prior = bindings[code] {
            if repeatKey { return prior.map { .key($0, true) } }
            // macOS may consume keyUp for Command shortcuts. A fresh press
            // supersedes that binding and must use the current layout.
        } else if repeatKey { return [] }
        var events = up(code)
        guard !symbols.isEmpty else { return events }
        if physical.contains(0xffeb) { commandBindings.insert(code) }
        bindings[code] = symbols
        events += symbols.map { .key($0, true) }
        return events
    }

    public mutating func up(_ code: UInt16) -> [VNCEvent] {
        guard let keys = bindings.removeValue(forKey: code) else { return [] }
        commandBindings.remove(code)
        let remaining = pressed
        return keys.reversed().filter { !remaining.contains($0) }.map { .key($0, false) }
    }

    public mutating func flags(_ flags: Set<UInt32>, changed: UInt32? = nil) -> [VNCEvent] {
        let before = pressed
        // Reconcile missing releases on ordinary input. Only a flagsChanged
        // edge for that modifier may introduce a new physical press.
        // AppKit sometimes consumes the regular key-up of a Command chord.
        // Leave keys held before Command and explicit menu holds untouched.
        if physical.contains(0xffeb), !flags.contains(0xffeb) {
            for code in commandBindings { bindings.removeValue(forKey: code) }
            commandBindings.removeAll()
        }
        physical.formIntersection(flags)
        if let changed, flags.contains(changed) { physical.insert(changed) }
        return changes(from: before)
    }

    public mutating func hold(_ key: UInt32, down: Bool) -> [VNCEvent] {
        let before = pressed
        if down { held.insert(key) } else { held.remove(key) }
        return changes(from: before)
    }

    public mutating func remote(_ key: UInt32, down: Bool) -> [VNCEvent] {
        if down { automation.insert(key) } else { automation.remove(key) }
        return [.key(key, down)]
    }

    public mutating func release(physicalOnly: Bool = false) -> [VNCEvent] {
        let before = pressed
        bindings.removeAll()
        commandBindings.removeAll()
        physical.removeAll()
        if !physicalOnly { held.removeAll(); automation.removeAll() }
        return changes(from: before)
    }

    private func changes(from before: Set<UInt32>) -> [VNCEvent] {
        let after = pressed
        return before.subtracting(after).sorted().map { .key($0, false) } +
               after.subtracting(before).sorted().map { .key($0, true) }
    }
}

/// Used separately at the tail of the queue and at the socket. On cancellation
/// only inputs actually sent on this connection need a matching release.
public struct VNCInputState {
    private var keys = Set<UInt32>()
    private var pointer: (Int, Int)?
    public init() {}
    public var releaseCount: Int { keys.count + (pointer == nil ? 0 : 1) }
    public var releases: [VNCEvent] {
        var result = keys.sorted().map { VNCEvent.key($0, false) }
        if let (x, y) = pointer { result.append(.pointer(x, y, 0)) }
        return result
    }
    public mutating func record(_ event: VNCEvent) {
        switch event {
        case .key(let key, let down):
            if down { keys.insert(key) } else { keys.remove(key) }
        case .pointer(let x, let y, let mask): pointer = mask == 0 ? nil : (x, y)
        default: break
        }
    }
}

public struct VNCEventQueue {
    private let capacity: Int
    private var tail = VNCInputState()
    private var events = [VNCEvent]()
    public init(capacity: Int = 16384) { self.capacity = capacity }
    public var isEmpty: Bool { events.isEmpty }
    public mutating func append(_ batch: [VNCEvent]) -> Bool {
        if batch.count == 1, case .pointer(_, _, let mask) = batch[0],
           case .pointer(_, _, let previous) = events.last, previous == mask {
            events[events.count - 1] = batch[0]
            tail.record(batch[0])
            return true
        }
        guard batch.count <= capacity - events.count else { return false }
        var next = tail
        for event in batch { next.record(event) }
        // Never accept a key or button press without space for its release.
        guard events.count + batch.count + next.releaseCount <= capacity else { return false }
        events.append(contentsOf: batch)
        tail = next
        return true
    }
    public mutating func drain() -> [VNCEvent] {
        defer { events = [] }
        return events
    }
}
