import Foundation

/// A temporary transport policy. The user's profile and desktop geometry never change.
public struct StreamPolicy: Equatable {
    public enum Mode: String {
        case focus = "Focus", strip = "Filmstrip", grid = "Grid", inactive = "Inactive"
        case background = "Background", hidden = "Hidden", capture = "MCP"
    }
    public let mode: Mode
    public let fps: Double
    public let jpeg: Int?
    public var interactive: Bool { mode == .focus || mode == .capture }

    public static let hidden = StreamPolicy(mode: .hidden, fps: 0.2, jpeg: 2)
    public static let capture = StreamPolicy(mode: .capture, fps: 30, jpeg: nil)
    public static func resolve(windowVisible: Bool, active: Bool, focused: Bool,
                               previewVisible: Bool, overview: Bool, count: Int) -> Self {
        guard windowVisible else { return .hidden }
        if focused {
            return active ? Self(mode: .focus, fps: 30, jpeg: nil)
                          : Self(mode: .inactive, fps: 8, jpeg: nil)
        }
        guard previewVisible else { return Self(mode: .background, fps: 1, jpeg: 2) }
        let limit = overview ? 6.0 : 3.0
        let share = (overview ? 48.0 : 30.0) / Double(max(1, count))
        return Self(mode: overview ? .grid : .strip, fps: min(limit, share < 1 ? share : share.rounded(.down)),
                    jpeg: overview ? 5 : 3)
    }

    public func encoding(profile: String, adaptive: Int) -> (quality: Int, compression: Int) {
        if let jpeg { return (profile == "economy" ? min(jpeg, 3) : jpeg, 1) }
        switch profile {
        case "text": return (-1, 1)
        case "economy": return (3, 6)
        case "balanced": return (7, 1)
        default: return (adaptive, 1)
        }
    }

    public func adaptedQuality(_ value: Int, frameInterval: Double) -> Int {
        guard mode == .focus, frameInterval > 0, frameInterval < 2 else { return value }
        if frameInterval > 0.35 { return max(3, value - 1) }
        if frameInterval < 0.08 { return min(9, value + 1) }
        return value
    }
}
