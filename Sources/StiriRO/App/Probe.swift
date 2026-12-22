import SwiftUI

/// TEMPORARY (memory measurements on the cloud Mac, removed before merging): parts of the reader
/// switched off from the environment, to see what each one costs.
enum Probe {
    private static let off = Set((ProcessInfo.processInfo.environment["NEWSRO_PROBE"] ?? "").split(separator: ",").map(String.init))
    static func isOff(_ part: String) -> Bool { off.contains(part) }
}

extension View {
    @ViewBuilder
    func probedSelection() -> some View {
        if Probe.isOff("selection") { self } else { textSelection(.enabled) }
    }
}
