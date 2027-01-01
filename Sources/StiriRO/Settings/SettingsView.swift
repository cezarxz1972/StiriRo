import StiriCore
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    // `@State` is a macro in the macOS 27.2 SDK whose plugin ships only with Xcode, so state
    // is declared with the `State` property-wrapper type directly (see README).
    private let diskBytesState = State<Int>(initialValue: 0)
    private var diskBytes: Int {
        get { diskBytesState.wrappedValue }
        nonmutating set { diskBytesState.wrappedValue = newValue }
    }
    private let statsShownState = State(initialValue: false)

    var body: some View {
        TabView {
            Tab("General", systemImage: "gearshape") {
                generalForm
            }
            Tab("Stocare", systemImage: "internaldrive") {
                StorageSettingsView()
                    .frame(width: 560)
            }
            Tab("Surse", systemImage: "antenna.radiowaves.left.and.right") {
                SourceHealthView()
                    .frame(width: 560, height: 420)
            }
            Tab("Surse RSS", systemImage: "dot.radiowaves.up.forward") {
                CustomSourcesSettingsView()
                    .frame(width: 620, height: 560)
            }
            Tab("Alerte & Notificări", systemImage: "bell.badge") {
                AlertSettingsView()
                    .frame(width: 560, height: 640)
            }
            Tab("Sincronizare & Backup", systemImage: "arrow.triangle.2.circlepath") {
                SyncSettingsView()
                    .frame(width: 560, height: 520)
            }
        }
        .scenePadding()
    }

    private var indexSummary: String {
        let status = model.nameIndexStatus
        let size = status.bytes.formatted(.byteCount(style: .file))
        let since = status.oldest.map { ", din \($0.formatted(.dateTime.month(.wide).year().locale(Locale(identifier: "ro_RO"))))" } ?? ""
        return "\(status.stories.formatted()) știri, \(size)\(since)"
    }

    private var titleSummary: String {
        let status = model.titleArchiveStatus
        return "\(status.stories.formatted()), \(status.bytes.formatted(.byteCount(style: .file)))"
    }

    private var generalForm: some View {
        @Bindable var model = model
        return Form {
            Section("Actualizare") {
                Picker("Reîmprospătare automată", selection: $model.refreshInterval) {
                    ForEach(RefreshInterval.allCases) { interval in
                        Text(interval.label).tag(interval)
                    }
                }
                Text("Nu se face nicio actualizare în fundal când fereastra e ascunsă, minimizată sau altă aplicație este în față (în afară de verificarea opțională pentru alerte). Modul Economie energie nu încetinește aplicația.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Conținut") {
                Toggle("Ascunde advertoriale, horoscop și articole promoționale", isOn: $model.hideNoise)
                LabeledContent("Text cititor") {
                    HStack {
                        Button("A−", action: model.decreaseFont)
                        Text("\(Int((model.readerFontScale * 100).rounded()))%")
                            .monospacedDigit()
                            .frame(width: 44)
                        Button("A+", action: model.increaseFont)
                    }
                }
            }

            Section("Arhivă de titluri") {
                Toggle("Adună titlurile din toți anii", isOn: $model.isTitleArchiveOn)
                if model.isBuildingProTVOfflineArchive {
                    Button("Oprește descărcarea arhivei ProTV", action: model.stopProTVOfflineArchive)
                } else {
                    Button("Descarcă arhiva Știrile ProTV (2008–prezent)", action: model.startProTVOfflineArchive)
                }
                LabeledContent("Titluri", value: titleSummary)
                if model.isTitleArchiveOn || model.isBuildingProTVOfflineArchive {
                    LabeledContent("Citit", value: "\(model.titleArchiveStatus.done) din \(model.titleArchiveStatus.total) liste")
                    if let current = model.titleArchiveStatus.current { LabeledContent("Acum", value: current) }
                }
                if model.titleArchiveStatus.stories > 0 {
                    Button("Șterge arhiva de titluri", role: .destructive, action: model.deleteTitleArchive)
                }
                Text("Caută găsește știrile vechi și fără ea: întreabă direct site-urile. „Descarcă arhiva Știrile ProTV” adună rapid pe acest Mac toate titlurile ProTV (sitemapuri lunare 2017–prezent în ritmul site-ului + Wayback Machine 2008–2016, fără „Ultimele știri”), ca să cauți instant offline.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Arhivă după nume") {
                Toggle("Indexează arhiva Știrile ProTV", isOn: $model.isNameIndexOn)
                LabeledContent("Indexate", value: indexSummary)
                if model.nameIndexStatus.stories > 0 {
                    Button("Șterge indexul", role: .destructive, action: model.deleteNameIndex)
                }
                Text("Citește încet, doar la priză și doar cât NewsRo e aplicația din față. Ține numai titlul, linkul și numele din fiecare știre, nu textul. În ritmul pe care îl acceptă site-ul, un an de știri durează aproape 200 de ore.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .task {
                while !Task.isCancelled {
                    await model.refreshNameIndexStatus()
                    await model.refreshTitleArchiveStatus()
                    try? await Task.sleep(for: .seconds(model.isBuildingProTVOfflineArchive ? 2 : 10))
                }
            }

            Section("Analiză") {
                LabeledContent("Statistici redacții") {
                    Button("Deschide…") { statsShownState.wrappedValue = true }
                }
                Text("Scorul de viteză al redacțiilor, distribuția pe categorii și top jurnaliști, calculate local doar când deschizi fereastra.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Spațiu local") {
                LabeledContent("Imagini în cache", value: diskBytes.formatted(.byteCount(style: .file)))
                HStack {
                    Button("Golește istoricul", role: .destructive, action: model.clearHistory)
                }
                Text("Limitele de stocare și curățarea automată sunt în fila Stocare. Articolele salvate se păstrează mereu.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
        .task { diskBytes = await ImagePipeline.shared.diskBytes() }
        .sheet(isPresented: statsShownState.projectedValue) {
            PressroomStatsView { name in
                model.filterByAuthor(name)
                model.openMainWindow?()
            }
            .environment(model)
        }
    }
}
