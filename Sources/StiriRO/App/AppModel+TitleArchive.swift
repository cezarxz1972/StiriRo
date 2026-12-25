import Foundation
import IOKit.ps
import StiriCore

extension AppModel {
    /// Starts or stops gathering the headlines of all years, as the setting says; only while NewsRo is
    /// the app in front. Leaving it stops the reading at once, coming back goes on where it stopped.
    func updateTitleArchive() {
        titleTask?.cancel()
        titleTask = nil
        guard isTitleArchiveOn, isBackgroundWorkAllowed, let titleArchive else { return }
        titleTask = Task(priority: .background) { [weak self] in
            // The first screen comes first.
            try? await Task.sleep(for: .seconds(20))
            guard !Task.isCancelled else { return }
            await titleArchive.build { [weak self] isLong in await self?.mayReadTitles(isLong: isLong) ?? false }
        }
    }

    /// Never while the person
    /// searches (both ask the same sites), nor hot or in Low Power Mode; the
    /// long lists only on the charger.
    private func mayReadTitles(isLong: Bool) -> Bool {
        let system = ProcessInfo.processInfo
        guard isBackgroundWorkAllowed, !search.isSearchingRemote, !search.isLoadingMore, !system.isLowPowerModeEnabled,
              system.thermalState.rawValue <= ProcessInfo.ThermalState.fair.rawValue else { return false }
        return !isLong || IOPSGetTimeRemainingEstimate() == kIOPSTimeRemainingUnlimited
    }

    func refreshTitleArchiveStatus() async {
        titleArchiveStatus = await titleArchive?.currentStatus() ?? TitleArchiveStatus()
    }

    func deleteTitleArchive() {
        isTitleArchiveOn = false
        Task {
            await titleArchive?.delete()
            await refreshTitleArchiveStatus()
        }
    }
}
