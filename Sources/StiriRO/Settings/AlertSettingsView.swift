import AppKit
import StiriCore
import SwiftUI

/// "Alerte & Notificări": master switch with macOS permission, keyword chips, watched outlets,
/// match mode, quiet hours, optional background check and a test notification.
struct AlertSettingsView: View {
    @Environment(AppModel.self) private var model
    // `@State` is a macro in the macOS 27.2 SDK whose plugin ships only with Xcode, so state
    // is declared with the `State` property-wrapper type directly (see README).
    private let newKeywordState = State<String>(initialValue: "")
    private var newKeyword: String {
        get { newKeywordState.wrappedValue }
        nonmutating set { newKeywordState.wrappedValue = newValue }
    }

    var body: some View {
        @Bindable var bindable = model
        let settings = model.alertSettings
        let permission = model.notifications.permission
        Form {
            Section {
                Toggle("Notificări active", isOn: Binding(
                    get: { settings.isEnabled },
                    set: { isOn in Task { await model.setAlertsEnabled(isOn) } }
                ))
                .disabled(permission == .unavailable)
                LabeledContent("Permisiune macOS") {
                    HStack(spacing: 8) {
                        Text(permission.label).foregroundStyle(permission == .authorized ? .primary : .secondary)
                        if permission == .denied {
                            Button("Deschide Setări sistem") { Self.openNotificationSettings() }
                        }
                    }
                }
                Text("Primești o notificare macOS doar pentru știrile pe subiectele sau sursele alese, chiar dacă \(Brand.name) nu e în prim-plan. O știre nu e notificată de două ori.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } header: {
                Text("Alerte & Notificări")
            }

            Section("Cuvinte-cheie") {
                if !settings.keywords.isEmpty {
                    FlowLayout(spacing: 6) {
                        ForEach(settings.keywords, id: \.self) { keyword in
                            KeywordChip(text: keyword) {
                                model.alertSettings.keywords.removeAll { $0 == keyword }
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
                HStack {
                    TextField("Adaugă", text: newKeywordState.projectedValue, prompt: Text("ex.: guvern, buget, transport, alertă meteo"))
                        .onSubmit(addKeywords)
                    Button("Adaugă", action: addKeywords)
                        .disabled(newKeyword.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                Text("Potrivire în titlu și rezumat, fără diacritice și fără majuscule („alerta meteo” găsește „ALERTĂ METEO”).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Surse urmărite") {
                ForEach(model.allSources) { source in
                    Toggle(isOn: Binding(
                        get: { model.alertSettings.watchedSources.contains(source) },
                        set: { isOn in
                            if isOn { model.alertSettings.watchedSources.insert(source) } else { model.alertSettings.watchedSources.remove(source) }
                        }
                    )) {
                        Label {
                            Text(source.displayName)
                        } icon: {
                            SourceMark(source: source, size: 18)
                        }
                    }
                }
                Picker("Regulă", selection: $bindable.alertSettings.matchMode) {
                    ForEach(AlertSettings.MatchMode.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.radioGroup)
            }

            Section("Ore de liniște") {
                Toggle("Fără notificări în intervalul", isOn: Binding(
                    get: { settings.quietHours != nil },
                    set: { model.alertSettings.quietHours = $0 ? QuietHours(startHour: 23, endHour: 7) : nil }
                ))
                if let quiet = settings.quietHours {
                    HStack {
                        Picker("De la", selection: Binding(
                            get: { quiet.startHour },
                            set: { model.alertSettings.quietHours = QuietHours(startHour: $0, endHour: quiet.endHour) }
                        )) {
                            ForEach(0..<24, id: \.self) { Text(String(format: "%02d:00", $0)).tag($0) }
                        }
                        Picker("până la", selection: Binding(
                            get: { quiet.endHour },
                            set: { model.alertSettings.quietHours = QuietHours(startHour: quiet.startHour, endHour: $0) }
                        )) {
                            ForEach(0..<24, id: \.self) { Text(String(format: "%02d:00", $0)).tag($0) }
                        }
                    }
                }
            }

            Section("Verificare în fundal") {
                Picker("Verifică știri noi", selection: $bindable.alertSettings.backgroundCheck) {
                    ForEach(AlertSettings.BackgroundCheck.allCases) { Text($0.label).tag($0) }
                }
                Text("Verifică sursele și când fereastra e ascunsă, minimizată sau închisă; \(Brand.name) rămâne pornită fără fereastră. Se oprește automat în modul Economie energie. Altfel, alertele vin la fiecare reîmprospătare.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                HStack {
                    Button("Trimite notificare de test", systemImage: "bell.badge") {
                        Task { await model.sendTestNotification() }
                    }
                    .disabled(permission == .unavailable || permission == .denied)
                    Spacer()
                    if settings.isEnabled && !settings.hasRules {
                        Text("Adaugă un cuvânt-cheie sau o sursă.")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .task { await model.notifications.refreshPermission() }
    }

    private func addKeywords() {
        let added = AlertSettings.parseKeywords(newKeyword)
        guard !added.isEmpty else { return }
        let existing = Set(model.alertSettings.keywords.map(RomanianText.normalize))
        model.alertSettings.keywords += added.filter { !existing.contains(RomanianText.normalize($0)) }
        newKeyword = ""
    }

    private static func openNotificationSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }
}

/// Removable keyword pill.
struct KeywordChip: View {
    let text: String
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            Text(text)
            Button(action: onRemove) {
                Image(systemName: "xmark.circle.fill").symbolRenderingMode(.hierarchical)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Elimină \(text)")
        }
        .font(.callout)
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .padding(.vertical, 4)
        .background(Theme.accent.opacity(0.14), in: .capsule)
    }
}

/// Wrapping row layout for chips.
struct FlowLayout: Layout {
    var spacing: Double = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let width = rows.map { $0.width }.max() ?? 0
        let height = rows.reduce(0) { $0 + $1.height } + spacing * Double(max(0, rows.count - 1))
        return CGSize(width: proposal.width ?? CGFloat(width), height: CGFloat(height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row {
        var indices: [Int] = []
        var width: Double = 0
        var height: Double = 0
    }

    private func arrange(width: Double, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var current = Row()
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let needed = current.indices.isEmpty ? size.width : current.width + spacing + size.width
            if needed > width, !current.indices.isEmpty {
                rows.append(current)
                current = Row()
            }
            current.width = current.indices.isEmpty ? size.width : current.width + spacing + size.width
            current.height = max(current.height, size.height)
            current.indices.append(index)
        }
        if !current.indices.isEmpty { rows.append(current) }
        return rows
    }
}
