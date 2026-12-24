import Foundation
import Testing
@testable import YomiCore

@Suite struct FileNameTests {
    @Test(arguments: [
        ("Plan.md", "Ideas", "Ideas.md"),
        ("Plan v1.2.md", "Plan v1.2", "Plan v1.2.md"),
        ("Plan.md", "Meeting 12.5", "Meeting 12.5.md"),
        ("Plan.md", "2026.12.24", "2026.12.24.md"),
        ("Plan.md", "Ideas.md", "Ideas.md"),
        ("Plan.md", "Ideas.txt", "Ideas.txt"),
        ("Plan.MD", "Ideas", "Ideas.MD"),
        ("data.csv", "data.json", "data.json"),
        ("data.csv", "data 1.2", "data 1.2.csv"),
        ("Makefile", "Notes 1.2", "Notes 1.2"),
        ("Report.pdf.md", "Report.pdf", "Report.pdf.md"),
        ("Report.pdf.md", "Report 2.pdf", "Report 2.pdf.md"),
        ("Report.pdf.md", "Report.pdf.md", "Report.pdf.md"),
        ("Report.pdf.md", "Report.txt", "Report.txt"),
        ("Report.pdf.md", "Report", "Report.md"),
    ])
    func keepsTheExtension(_ old: String, _ new: String, _ expected: String) {
        #expect(NoteKind.fileName(renaming: old, to: new) == expected)
    }

    @Test func packagesStayPackages() {
        #expect(NoteKind.fileName(renaming: "Plan.rtfd", to: "Plan.txt", isPackage: true) == "Plan.txt.rtfd")
        #expect(NoteKind.fileName(renaming: "Plan.rtfd", to: "Ideas.rtfd", isPackage: true) == "Ideas.rtfd")
    }

    @Test func whatsInAFolderGoesWithIt() {
        let urls = ["/n/a", "/n/a/x.md", "/n/a/b/y.md", "/n/ab.md", "/n/c/z.md"].map { URL(fileURLWithPath: $0) }
        #expect(NoteAddress.outermost(urls).map(\.path) == ["/n/a", "/n/ab.md", "/n/c/z.md"])
    }
}
