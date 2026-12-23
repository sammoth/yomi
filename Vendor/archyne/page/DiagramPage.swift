import Foundation

/// The diagram editor's page, as scripts/build-archyne.sh built it.
public enum DiagramPage {
    public static let folder = Bundle.module.resourceURL!.appendingPathComponent("dist", isDirectory: true)
}
