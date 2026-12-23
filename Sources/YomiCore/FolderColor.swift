import Foundation

/// What tells one notes folder's notes from another's, when several are open.
public enum FolderColor: String, CaseIterable, Sendable {
    case blue, orange, green, pink, purple, yellow, teal, red

    /// As in CSS. Bright enough for black.
    public var hex: String {
        switch self {
        case .blue: "#4C9DFF"
        case .orange: "#FF9F43"
        case .green: "#4FD07A"
        case .pink: "#FF7AB6"
        case .purple: "#B58CFF"
        case .yellow: "#F2D04B"
        case .teal: "#3FD0D4"
        case .red: "#FF6B64"
        }
    }

    /// A colour for each folder: the one chosen for it, or else the one it
    /// had before, or else the first that no other folder has.
    public static func assign(chosen: [FolderColor?], before: [FolderColor?]) -> [FolderColor] {
        var colors = chosen
        var used = Set(chosen.compactMap { $0 })
        for i in colors.indices where colors[i] == nil {
            if let old = before[i], used.insert(old).inserted { colors[i] = old }
        }
        return colors.enumerated().map { i, color in
            if let color { return color }
            let new = allCases.first { !used.contains($0) } ?? allCases[i % allCases.count]
            used.insert(new)
            return new
        }
    }
}
