import Foundation
import IOKit.ps
import StiriCore

extension AppModel {
    /// Starts or stops reading ProTV's archive for the names in it, as the setting says;
    /// only while NewsRo is the app in front.
    func updateNameIndexing() {
        indexTask?.cancel()
        indexTask = nil
        guard let nameIndex else { return }
        guard isNameIndexOn, isBackgroundWorkAllowed else { return }
        indexTask = Task(priority: .background) {
            // A quick look at the app starts nothing.
            try? await Task.sleep(for: .seconds(20))
            guard !Task.isCancelled else { return }
            await nameIndex.build {
                // On the charger and not hot: indexing never costs battery.
                IOPSGetTimeRemainingEstimate() == kIOPSTimeRemainingUnlimited
                    && ProcessInfo.processInfo.thermalState.rawValue <= ProcessInfo.ThermalState.fair.rawValue
            }
        }
    }

    func refreshNameIndexStatus() async {
        nameIndexStatus = await nameIndex?.status() ?? NameIndexStatus()
    }

    func deleteNameIndex() {
        isNameIndexOn = false
        Task {
            await nameIndex?.delete()
            await refreshNameIndexStatus()
        }
    }
}
