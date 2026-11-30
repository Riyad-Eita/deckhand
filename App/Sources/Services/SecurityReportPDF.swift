import UIKit

/// Renders the security report (DeckhandCore's Markdown) as an A4 PDF with the system print engine.
enum SecurityReportPDF {
    /// The small Markdown subset the report uses: headings, lists, tables, bold, rules and soft line breaks.
    static func html(_ md: String) -> String {
        func esc(_ s: String) -> String {
            s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
        }
        func inline(_ s: String) -> String {
            var out = esc(s).replacingOccurrences(of: "\\|", with: "|")
            while let a = out.range(of: "**"), let b = out.range(of: "**", range: a.upperBound..<out.endIndex) {
                out.replaceSubrange(b, with: "</strong>"); out.replaceSubrange(a, with: "<strong>")
            }
            return out.replacingOccurrences(of: "  \n", with: "<br>")
        }
        var html = "", list = false, table = false, header = true
        func close() {
            if list { html += "</ul>"; list = false }
            if table { html += "</table>"; table = false }
        }
        let lines = md.replacingOccurrences(of: "  \n  ", with: "  \u{2028}").split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        for raw in lines {
            let line = raw.replacingOccurrences(of: "\u{2028}", with: "<br>")
            if line.hasPrefix("## ") { close(); html += "<h2>\(inline(String(line.dropFirst(3))))</h2>" }
            else if line.hasPrefix("# ") { close(); html += "<h1>\(inline(String(line.dropFirst(2))))</h1>" }
            else if line.hasPrefix("- ") {
                if !list { close(); html += "<ul>"; list = true }
                html += "<li>\(inline(String(line.dropFirst(2))).replacingOccurrences(of: "&lt;br&gt;", with: "<br>"))</li>"
            } else if line.hasPrefix("|") {
                if line.hasPrefix("|---") { header = false; continue }
                if !table { close(); html += "<table>"; table = true; header = true }
                let cells = line.dropFirst().dropLast().components(separatedBy: " | ").map { $0.trimmingCharacters(in: .whitespaces) }
                let tag = header ? "th" : "td"
                html += "<tr>" + cells.map { "<\(tag)>\(inline($0))</\(tag)>" }.joined() + "</tr>"
            } else if line == "---" { close(); html += "<hr>" }
            else if line.isEmpty { close() }
            else { close(); html += "<p>\(inline(line))</p>" }
        }
        close()
        return """
        <html><head><meta charset="utf-8"><style>
        body { font-family: -apple-system, Helvetica; font-size: 10.5pt; color: #1c1d21; line-height: 1.4; }
        h1 { font-size: 20pt; margin: 0 0 4pt; } h2 { font-size: 13pt; margin: 16pt 0 6pt; border-bottom: 1px solid #ddd; padding-bottom: 3pt; }
        table { border-collapse: collapse; width: 100%; } th, td { text-align: left; padding: 4pt 6pt; border-bottom: 1px solid #e6e6e6; vertical-align: top; }
        th { font-size: 9pt; color: #666; } li { margin-bottom: 5pt; } hr { border: 0; border-top: 1px solid #ddd; margin-top: 18pt; }
        p { margin: 4pt 0; }
        </style></head><body>\(html)</body></html>
        """
    }

    @MainActor static func pdf(_ md: String) -> Data {
        let page = CGRect(x: 0, y: 0, width: 595.2, height: 841.8)   // A4 in points
        let renderer = UIPrintPageRenderer()
        renderer.addPrintFormatter(UIMarkupTextPrintFormatter(markupText: html(md)), startingAtPageAt: 0)
        renderer.setValue(page, forKey: "paperRect")
        renderer.setValue(page.insetBy(dx: 48, dy: 54), forKey: "printableRect")
        let data = NSMutableData()
        UIGraphicsBeginPDFContextToData(data, page, nil)
        renderer.prepare(forDrawingPages: NSRange(location: 0, length: renderer.numberOfPages))
        for i in 0..<renderer.numberOfPages {
            UIGraphicsBeginPDFPage()
            renderer.drawPage(at: i, in: UIGraphicsGetPDFContextBounds())
        }
        UIGraphicsEndPDFContext()
        return data as Data
    }
}
