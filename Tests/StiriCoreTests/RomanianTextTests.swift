import Foundation
import Testing
@testable import StiriCore

@Suite("Romanian text")
struct RomanianTextTests {
    @Test("Comma-below and legacy cedilla diacritics fold to the same ASCII")
    func foldsDiacritics() {
        #expect(RomanianText.normalize("Ştiinţă și țară, ÎNVĂȚĂMÂNT") == "stiinta si tara  invatamant")
        #expect(RomanianText.normalize("preşedintele") == RomanianText.normalize("președintele"))
    }

    @Test("Stopwords and short words are removed")
    func stopwords() {
        let tokens = RomanianText.tokens("Ce s-a întâmplat după explozia de la fabrica din Serbia")
        #expect(tokens.contains("explozia"))
        #expect(tokens.contains("serbia"))
        #expect(!tokens.contains("dupa"))
        #expect(!tokens.contains("din"))
        #expect(!tokens.contains("ce"))
    }

    @Test("Inflected forms share a stem")
    func stems() {
        #expect(RomanianText.stem("exploziile") == RomanianText.stem("exploziilor"))
        #expect(RomanianText.stem("guvernul") == RomanianText.stem("guvernului"))
    }
}
