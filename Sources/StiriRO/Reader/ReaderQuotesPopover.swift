import StiriCore
import SwiftUI

/// Every editorial quote of the open article, extracted locally, with the speaker when the
/// sentence names one, 1-click „Copiază citatul" and „Copiază toate citatele (MD)".
struct ReaderQuotesPopover: View {
    let article: Article
    let reader: ReaderModel

    @Environment(AppModel.self) private var model

    var body: some View {
        let quotes = reader.quotes
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("Citate")
                    .font(.headline)
                Text(quotes.isEmpty ? "" : "\(quotes.count)")
                    .font(.headline)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Spacer()
                if !quotes.isEmpty {
                    Button("Copiază toate citatele (MD)", systemImage: "doc.on.doc") {
                        model.copyAllQuotes(quotes, from: article, content: reader.content)
                    }
                    .controlSize(.small)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            Divider()
            if quotes.isEmpty {
                ContentUnavailableView("Niciun citat", systemImage: "quote.opening",
                                       description: Text("Articolul nu conține citate între ghilimele de cel puțin 20 de caractere."))
                    .frame(width: 380, height: 200)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(quotes) { quote in
                            QuoteRow(quote: quote) {
                                model.copyQuote(quote, from: article, content: reader.content)
                            }
                            if quote.id != quotes.last?.id { Divider().padding(.leading, 16) }
                        }
                    }
                }
                .frame(width: 420)
                .frame(maxHeight: 460)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct QuoteRow: View {
    let quote: ExtractedQuote
    let onCopy: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Capsule().fill(Theme.accent).frame(width: 3)
            VStack(alignment: .leading, spacing: 6) {
                Text("„\(quote.text)”")
                    .font(.system(size: 14, design: .serif))
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                HStack {
                    if let speaker = quote.speaker {
                        Label(speaker, systemImage: "person.wave.2")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Copiază citatul", systemImage: "doc.on.doc", action: onCopy)
                        .buttonStyle(.borderless)
                        .controlSize(.small)
                        .help("„…” — Sursă, Autor (DD.MM.YYYY HH:mm) | link")
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }
}
