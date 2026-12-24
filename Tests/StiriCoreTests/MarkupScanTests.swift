import Foundation
import Testing
@testable import StiriCore

struct MarkupScanTests {
    @Test func findsEveryStartWhateverTheCase() {
        let html = "ăî<META a><metadata><meta b>"
        #expect(MarkupScan.starts(of: "<meta", in: html).count == 3)
        #expect(MarkupScan.matches(of: /<meta\b[^>]*>/.ignoresCase(), startingWith: "<meta", in: html).map { String($0.output) }
            == ["<META a>", "<meta b>"])
        #expect(MarkupScan.starts(of: "<meta", in: html, ignoringCase: false).count == 2)
        #expect(!MarkupScan.contains("<script", in: "<scrip"))
    }

    @Test func aMatchInsideAnotherIsNotCounted() {
        let found = MarkupScan.matches(of: /<a[^>]*>(.*?)<\/a>/, startingWith: "<a", in: "<a><a>x</a><a>y</a>")
        #expect(found.map { String($0.output.1) } == ["<a>x", "y"])
    }

    @Test func datesAreReadByTheirOwnKey() {
        let html = #"{"dateModified": "2026-12-24T10:00:00Z", "datePublished" : "2026-12-23T09:00:00Z"}"#
        let page = PageMetadataParser.parse(html: html, url: URL(string: "https://www.digi24.ro/a")!)
        #expect(page.publishedAt == ISO8601DateFormatter().date(from: "2026-12-23T09:00:00Z"))
        #expect(page.modifiedAt == ISO8601DateFormatter().date(from: "2026-12-24T10:00:00Z"))
    }
}
