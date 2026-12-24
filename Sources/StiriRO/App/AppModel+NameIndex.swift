import Foundation
import IOKit.ps
import StiriCore

extension AppModel {
    /// Starts or stops reading ProTV's archive for the names in it, as the setting says.
    func updateNameIndexing() {
        indexTask?.cancel()
        indexTask = nil
        guard let nameIndex else { return }
        guard isNameIndexOn else { return }
        indexTask = Task(priority: .background) {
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
