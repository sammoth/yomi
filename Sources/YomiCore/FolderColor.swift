import Foundation

/// What tells one notes folder's notes from another's, when several are open.
public enum FolderColor: String, CaseIterable, Sendable {
    case blue, orange, green, pink, purple, yellow, teal, red
    /// For no colour. Only when it's chosen.
    case white

    /// As in CSS. Pastel shades, light enough for black.
    public var hex: String {
        switch self {
        case .blue: "#92BDF5"
        case .orange: "#F5BE92"
        case .green: "#A3D9A9"
        case .pink: "#F2AECB"
        case .purple: "#C6B2F0"
        case .yellow: "#F0DE9B"
        case .teal: "#A5C9CB"
        case .red: "#F2A09B"
        case .white: "#EDEDED"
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
            let given = allCases.filter { $0 != .white }
            let new = given.first { !used.contains($0) } ?? given[i % given.count]
            used.insert(new)
            return new
        }
    }
}
