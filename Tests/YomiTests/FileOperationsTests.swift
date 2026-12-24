import Foundation
import Testing
@testable import Yomi

@MainActor
@Suite struct FileOperationsTests {
    @Test func saysWhichFilesFailed() {
        func problem(_ names: [String], of count: Int) -> [String?] {
            let error = FileOperations.problem(names.map { (URL(fileURLWithPath: "/notes/" + $0), CocoaError(.fileWriteOutOfSpace, userInfo: [NSLocalizedDescriptionKey: "Full."])) }, of: count, "moved")
            return [error.localizedDescription, (error as NSError).localizedRecoverySuggestion]
        }
        #expect(problem(["a.md"], of: 1)[0] == "Full.")
        #expect(problem(["a.md", "b.md"], of: 4) == ["2 of 4 couldn\u{2019}t be moved.", "\u{201C}a.md\u{201D}: Full.\n\u{201C}b.md\u{201D}: Full.\n\nThe other 2 were moved."])
        #expect(problem(["a.md"], of: 2)[1] == "\u{201C}a.md\u{201D}: Full.\n\nThe other one was moved.")
        #expect(problem(["a.md", "b.md"], of: 2)[1] == "\u{201C}a.md\u{201D}: Full.\n\u{201C}b.md\u{201D}: Full.")
        #expect(problem((1...12).map { "\($0)" }, of: 12)[1]?.hasSuffix("\nand 2 more") == true)
    }
}
