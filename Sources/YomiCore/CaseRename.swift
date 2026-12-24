import Foundation

/// Renaming `plan` to `Plan`. Most disks take those for the same name, so it
/// goes by way of another one.
public enum CaseRename {
    /// If it can't get the new name it has the old one again after this.
    public static func rename(_ url: URL, to target: URL, move: (URL, URL) throws -> Void = { try FileManager.default.moveItem(at: $0, to: $1) }) throws {
        let between = url.deletingLastPathComponent().appendingPathComponent(".yomi-rename-\(UUID().uuidString)")
        try move(url, between)
        do { try move(between, target) } catch {
            do { try move(between, url) } catch {
                // Nothing shows a file with such a name.
                throw CocoaError(.fileWriteUnknown, userInfo: [
                    NSLocalizedDescriptionKey: "\u{201C}\(url.lastPathComponent)\u{201D} couldn\u{2019}t be renamed, and is now called \u{201C}\(between.lastPathComponent)\u{201D}, which is hidden in Finder.",
                    NSLocalizedRecoverySuggestionErrorKey: "It\u{2019}s in \(url.deletingLastPathComponent().path). \(error.localizedDescription)",
                    NSUnderlyingErrorKey: error,
                ])
            }
            throw error
        }
    }
}
