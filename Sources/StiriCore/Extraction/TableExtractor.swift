import Foundation
import SwiftSoup

/// Reads an HTML `<table>` into plain rows. Layout tables (one column, one row, nested tables)
/// return nil: the walker then reads their cells as ordinary text.
enum TableExtractor {
    static let maxRows = 200
    static let maxColumns = 12

    static func table(from element: Element) -> ArticleBlock? {
        guard (try? element.select("table").count) == 1 else { return nil }
        let rowElements = ((try? element.select("tr").array()) ?? []).prefix(maxRows)
        var rows: [[String]] = []
        var headerFlags: [Bool] = []
        /// Column → (text, rows still covered) of a `rowspan` cell from above.
        var carried: [Int: (text: String, left: Int)] = [:]

        for row in rowElements {
            let cells = row.children().array().filter { ["td", "th"].contains($0.tagName().lowercased()) }
            var values: [String] = []
            func fillCarried() {
                while values.count < maxColumns, let above = carried[values.count], above.left > 0 {
                    carried[values.count] = (above.text, above.left - 1)
                    values.append(above.text)
                }
            }
            for cell in cells where values.count < maxColumns {
                fillCarried()
                let text = HTMLText.collapseWhitespace((try? cell.text()) ?? "")
                let rowspan = Int((try? cell.attr("rowspan")) ?? "") ?? 1
                let colspan = min(max(1, Int((try? cell.attr("colspan")) ?? "") ?? 1), maxColumns)
                for offset in 0..<colspan where values.count < maxColumns {
                    if rowspan > 1 { carried[values.count] = (offset == 0 ? text : "", rowspan - 1) }
                    values.append(offset == 0 ? text : "")
                }
            }
            fillCarried()
            guard values.contains(where: { !$0.isEmpty }) else { continue }
            rows.append(values)
            headerFlags.append(isHeader(cells))
        }

        let width = rows.map(\.count).max() ?? 0
        guard width >= 2, rows.count >= 2 else { return nil }
        // Real data is made of short cells; a page laid out with a table holds paragraphs.
        guard rows.joined().allSatisfy({ $0.count <= 400 }) else { return nil }
        rows = rows.map { $0 + Array(repeating: "", count: width - $0.count) }
        // Columns that are empty everywhere (spacers) are dropped.
        let columns = (0..<width).filter { column in rows.contains { !$0[column].isEmpty } }
        guard columns.count >= 2 else { return nil }
        rows = rows.map { row in columns.map { row[$0] } }

        let headers = headerFlags[0] ? rows.removeFirst() : []
        return .table(headers: headers, rows: rows)
    }

    /// A row of `<th>`, inside `<thead>`, or with every filled cell in bold.
    private static func isHeader(_ cells: [Element]) -> Bool {
        guard !cells.isEmpty else { return false }
        if cells.allSatisfy({ $0.tagName().lowercased() == "th" }) { return true }
        if cells[0].parent()?.parent()?.tagName().lowercased() == "thead" { return true }
        return cells.allSatisfy { cell in
            let text = HTMLText.collapseWhitespace((try? cell.text()) ?? "")
            let bold = HTMLText.collapseWhitespace((try? cell.select("strong, b").text()) ?? "")
            return !text.isEmpty && text == bold
        }
    }
}
