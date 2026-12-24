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

            Section("Arhivă după nume") {
                Toggle("Indexează arhiva Știrile ProTV", isOn: $model.isNameIndexOn)
                LabeledContent("Indexate", value: indexSummary)
                if model.nameIndexStatus.stories > 0 {
                    Button("Șterge indexul", role: .destructive, action: model.deleteNameIndex)
                }
                Text("Citește încet, doar la priză, câtă vreme aplicația e deschisă. Ține numai titlul, linkul și numele din fiecare știre, nu textul. Un an de știri durează cam 20 de ore.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .task {
                while !Task.isCancelled {
                    await model.refreshNameIndexStatus()
                    try? await Task.sleep(for: .seconds(10))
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
