import StiriCore
import SwiftUI

/// "Tot site-ul" / "Inspectorul PRO" / "3 microsite-uri": narrows Știrile ProTV to parts of its site.
/// Sits right beside the outlet's chip in Caută, Ediție pe dată and Briefing.
struct SubsiteMenu: View {
    let selection: Set<String>
    /// Stories of each part, when they are all known (one day): shown next to the names.
    var counts: [String: Int] = [:]
    let onChange: (Set<String>) -> Void

    var body: some View {
        Menu {
            Toggle("Tot site-ul", isOn: Binding(get: { selection.isEmpty }, set: { _ in onChange([]) }))
            let present = ProTVEcosystemRegistry.all.filter { counts[$0.id] != nil }.sorted { (counts[$0.id] ?? 0) > (counts[$1.id] ?? 0) }
            if !present.isEmpty {
                Section("În această zi") { ForEach(present.prefix(10), content: toggle) }
            }
            Divider()
            ForEach(ProTVEcosystemRegistry.groups, id: \.category) { group in
                Menu(group.category.title) { ForEach(group.subsites, content: toggle) }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "square.grid.2x2").font(.caption)
                Text(ProTVEcosystemRegistry.title(of: selection) ?? "Tot site-ul").lineLimit(1)
                Image(systemName: "chevron.down").font(.caption2.weight(.semibold)).opacity(0.7)
            }
            .font(.callout.weight(selection.isEmpty ? .regular : .semibold))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .foregroundStyle(selection.isEmpty ? Color.primary : Color.white)
            .pillSurface(isOn: !selection.isEmpty)
            .contentShape(.capsule)
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .fixedSize()
        .help("Alege emisiuni, secțiuni sau microsite-uri Știrile ProTV")
        .accessibilityLabel("Microsite-uri Știrile ProTV")
        .accessibilityValue(ProTVEcosystemRegistry.title(of: selection) ?? "Tot site-ul")
    }

    private func toggle(_ part: ProTVSubsite) -> some View {
        Toggle(isOn: Binding(get: { selection.contains(part.id) }, set: { isOn in
            onChange(isOn ? selection.union([part.id]) : selection.subtracting([part.id]))
        })) {
            Text(counts[part.id].map { "\(part.displayName) (\($0))" } ?? part.displayName)
        }
    }
}

/// "Inspectorul PRO" after the outlet's logo: which part of the Știrile ProTV site a story is from.
/// Everyday news sections carry no tag.
struct SubsiteTag: View {
    let article: Article

    var body: some View {
        if let part = article.subsite, part.category != .news {
            Text("· \(part.displayName)")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .accessibilityLabel(part.displayName)
        }
    }
}

/// One calm line while a day's archive is read: "Arhivă Știrile ProTV · 14 mai 2012 · pagina 10118 ·
/// 18 articole găsite", with "Oprește".
struct ArchiveProgressStrip: View {
    let line: String
    let onStop: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Spinner(.small)
            Text(line)
                .font(.callout)
                .monospacedDigit()
                .lineLimit(2)
            Spacer(minLength: 0)
            Button("Oprește", systemImage: "stop.circle", action: onStop)
                .controlSize(.small)
                .help("Rezultatele găsite până acum rămân")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .cardSurface(radius: Theme.innerRadius)
        .accessibilityElement(children: .contain)
    }
}

/// The same day in any year of the archives, 2008 to today.
struct YearMenu: View {
    let day: CalendarDay
    let onSelect: (Int) -> Void

    var body: some View {
        Picker("Anul", selection: Binding(get: { day.year }, set: { if $0 != day.year { onSelect($0) } })) {
            ForEach(years, id: \.self) { Text(String($0)).tag($0) }
        }
        .pickerStyle(.menu)
        .labelsHidden()
        .monospacedDigit()
        .fixedSize()
        .help("Aceeași zi, în alt an")
    }

    private var years: [Int] {
        let all = ArchiveDateFilter.years()
        return all.contains(day.year) ? all : (all + [day.year]).sorted(by: >)
    }
}
