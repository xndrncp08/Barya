import Foundation
import Testing
import UIKit
@testable import Barya

struct StatementImportTests {
    static let lines = ["SYNTHETIC TEST DATA", "Pay Date Nov 27, 2026", "Gross Pay 1,000.00 20,000.00", "Net Pay 825.73 16,514.60"]

    /// Writes a one-page PDF, either with a text layer or as a picture of the text only.
    static func pdf(scanned: Bool) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".pdf")
        let bounds = CGRect(x: 0, y: 0, width: 612, height: 792)
        let attributes: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 22)]
        let text = lines.joined(separator: "\n")
        try UIGraphicsPDFRenderer(bounds: bounds).writePDF(to: url) { context in
            context.beginPage()
            if scanned {
                let image = UIGraphicsImageRenderer(size: bounds.size).image { _ in
                    UIColor.white.setFill()
                    UIRectFill(bounds)
                    text.draw(in: bounds.insetBy(dx: 40, dy: 60), withAttributes: attributes)
                }
                image.draw(in: bounds)
            } else {
                text.draw(in: bounds.insetBy(dx: 40, dy: 60), withAttributes: attributes)
            }
        }
        return url
    }

    @Test func textLayerIsReadAndHashedOnDevice() async throws {
        let url = try Self.pdf(scanned: false)
        defer { try? FileManager.default.removeItem(at: url) }
        let result = try await StatementExtractor().extract(from: url)
        #expect(result.source == .pdf && result.recognizedPages == 0)
        #expect(result.text.contains("Net Pay 825.73 16,514.60"))
        #expect(result.hash == StatementExtractor.digest(result.text) && result.hash.count == 64)
        #expect(result.hash.wholeMatch(of: /[0-9a-f]{64}/) != nil)
    }

    @Test func pageWithoutTextLayerIsRecognizedWithVision() async throws {
        let url = try Self.pdf(scanned: true)
        defer { try? FileManager.default.removeItem(at: url) }
        let result = try await StatementExtractor().extract(from: url)
        #expect(result.recognizedPages == 1)
        #expect(result.text.localizedCaseInsensitiveContains("net pay"))
        #expect(result.text.contains("825.73"))
    }

    @Test func recognizedPiecesAreRebuiltIntoRows() {
        let pieces: [(box: CGRect, text: String)] = [
            (CGRect(x: 0.6, y: 0.495, width: 0.1, height: 0.02), "825.73"),
            (CGRect(x: 0.1, y: 0.7, width: 0.2, height: 0.02), "Gross Pay"),
            (CGRect(x: 0.1, y: 0.5, width: 0.2, height: 0.02), "Net Pay"),
            (CGRect(x: 0.6, y: 0.7, width: 0.1, height: 0.02), "1,000.00")
        ]
        #expect(StatementExtractor.rows(pieces) == "Gross Pay 1,000.00\nNet Pay 825.73")
    }

    static let parsed = ParsedStatement(parser: "statement-text-v1", fields: [
        .init(name: "payDate", value: "2026-11-27", ytd: nil, confidence: "high", line: 2, source: "Pay Date Nov 27, 2026"),
        .init(name: "periodEnd", value: "2026-11-21", ytd: nil, confidence: "high", line: 4, source: "Period End 2026-11-21"),
        .init(name: "gross", value: "1000.00", ytd: "20000.00", confidence: "high", line: 6, source: "Gross Pay 1,000.00 20,000.00"),
        .init(name: "cpp", value: "54.31", ytd: "1086.20", confidence: "high", line: 7, source: "CPP 54.31 1,086.20"),
        .init(name: "ei", value: "16.40", ytd: "328.00", confidence: "high", line: 8, source: "EI 16.40 328.00"),
        .init(name: "incomeTax", value: "103.56", ytd: nil, confidence: "medium", line: 9, source: "Income Tax 103.56"),
        .init(name: "net", value: "825.73", ytd: "16514.60", confidence: "high", line: 11, source: "Net Pay 825.73 16,514.60")
    ], checks: [])
    static let extracted = StatementExtractor.Result(text: "synthetic", hash: String(repeating: "b", count: 64), source: .pdf, recognizedPages: 0)

    @Test func reviewedDraftBecomesAnExactStatement() throws {
        var draft = StatementDraft(parsed: Self.parsed, extracted: Self.extracted)
        #expect(!draft.includeYTD && draft.values["ytdPensionable"] == nil && draft.values["ytdCpp2"] == nil)
        draft.includeYTD = true
        draft.values["ytdPensionable"] = "20000"
        draft.values["ytdCpp2"] = "0"
        let job = UUID()
        let statement = try #require(draft.statement(employmentId: job))
        #expect(statement.gross == "1000" && statement.net == "825.73" && statement.cpp == "54.31" && statement.cpp2 == nil)
        #expect(statement.payDate == "2026-11-27" && statement.periodEnd == "2026-11-21" && statement.periodStart == nil)
        #expect(statement.documentHash == Self.extracted.hash && statement.source == .pdf && statement.employmentId == job)
        #expect(statement.ytd == YearToDate(asOf: "2026-11-27", pensionable: "20000", cpp: "1086.2", cpp2: "0", ei: "328"))
    }

    @Test func draftRejectsWhatTheAPIRejects() {
        var draft = StatementDraft(parsed: Self.parsed, extracted: Self.extracted)
        draft.values["net"] = "1000.01"
        #expect(draft.statement(employmentId: UUID()) == nil)
        draft.values["net"] = "-5"
        #expect(draft.statement(employmentId: UUID()) == nil)
        draft.values["net"] = "825.73"
        draft.values["payDate"] = "Nov 27"
        #expect(draft.statement(employmentId: UUID()) == nil)
        draft.values["payDate"] = "2026-11-27"
        draft.values["cpp"] = "1.234"
        #expect(draft.statement(employmentId: UUID()) == nil)
        draft.values["cpp"] = ""
        #expect(draft.statement(employmentId: UUID()) == nil)
        draft.values["otherDeductions"] = "54.31"
        let saved = draft.statement(employmentId: UUID())
        #expect(saved != nil && saved?.cpp == nil)
    }

    @Test func duplicateTextOrPayDateIsFlagged() {
        let draft = StatementDraft(parsed: Self.parsed, extracted: Self.extracted)
        let earlier = PayStatement(employmentId: UUID(), documentHash: Self.extracted.hash, source: .pdf, periodEnd: "2026-11-07",
                                   payDate: "2026-11-13", gross: "1.00", net: "1.00")
        #expect(draft.duplicate(of: [earlier], employmentId: earlier.employmentId))
        var other = earlier
        other.documentHash = nil
        #expect(!draft.duplicate(of: [other], employmentId: earlier.employmentId))
    }
}
