import CryptoKit
import Foundation
import PDFKit
import UIKit
import Vision

/// Reads statement text on this device. The document is never uploaded; only the extracted text is sent to Barya's API.
nonisolated struct StatementExtractor {
    enum Problem: LocalizedError {
        case unreadable, empty, tooLong
        var errorDescription: String? {
            switch self {
            case .unreadable: "Barya could not open this file. Choose a PDF or an image of a pay statement."
            case .empty: "No text was found in this document."
            case .tooLong: "This document has more text than a single pay statement. Choose the statement page only."
            }
        }
    }

    struct Result: Sendable {
        let text: String
        let hash: String
        let source: PayStatement.Source
        let recognizedPages: Int
    }

    static let limit = 60_000

    @concurrent
    func extract(from url: URL) async throws -> Result {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let isPDF = url.pathExtension.lowercased() == "pdf"
        var recognized = 0
        let text: String
        if isPDF {
            guard let document = PDFDocument(url: url), !document.isLocked else { throw Problem.unreadable }
            var pages: [String] = []
            for index in 0..<document.pageCount {
                try Task.checkCancellation()
                guard let page = document.page(at: index) else { continue }
                let layer = page.string ?? ""
                if layer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let image = Self.render(page) {
                    // A scanned page has no text layer; read it with on-device text recognition.
                    pages.append(try Self.recognize(image))
                    recognized += 1
                } else {
                    pages.append(layer)
                }
            }
            text = pages.joined(separator: "\n")
        } else {
            guard let image = UIImage(contentsOfFile: url.path)?.cgImage else { throw Problem.unreadable }
            text = try Self.recognize(image)
            recognized = 1
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw Problem.empty }
        guard trimmed.count <= Self.limit else { throw Problem.tooLong }
        return Result(text: trimmed, hash: Self.digest(trimmed), source: isPDF ? .pdf : .image, recognizedPages: recognized)
    }

    static func digest(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func render(_ page: PDFPage) -> CGImage? {
        let bounds = page.bounds(for: .mediaBox)
        let scale = min(3, 2400 / max(bounds.width, bounds.height, 1))
        return page.thumbnail(of: CGSize(width: bounds.width * scale, height: bounds.height * scale), for: .mediaBox).cgImage
    }

    /// Recognizes text and rebuilds rows, so a label and its amounts stay on one line as the parser expects.
    static func recognize(_ image: CGImage) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: image).perform([request])
        let pieces = (request.results ?? []).compactMap { observation -> (box: CGRect, text: String)? in
            observation.topCandidates(1).first.map { (observation.boundingBox, $0.string) }
        }
        return rows(pieces)
    }

    /// Groups observations whose vertical centres fall within half a line height, top to bottom, left to right.
    static func rows(_ pieces: [(box: CGRect, text: String)]) -> String {
        var lines: [(mid: CGFloat, height: CGFloat, items: [(x: CGFloat, text: String)])] = []
        for piece in pieces.sorted(by: { $0.box.midY > $1.box.midY }) {
            if let index = lines.lastIndex(where: { abs($0.mid - piece.box.midY) < max($0.height, piece.box.height) / 2 }) {
                lines[index].items.append((piece.box.minX, piece.text))
            } else {
                lines.append((piece.box.midY, piece.box.height, [(piece.box.minX, piece.text)]))
            }
        }
        return lines.map { $0.items.sorted { $0.x < $1.x }.map(\.text).joined(separator: " ") }.joined(separator: "\n")
    }
}

/// A PDF handed over by the Share Extension through the App Group container. It holds no credentials.
enum SharedInbox {
    static let group = Bundle.main.object(forInfoDictionaryKey: "BaryaAppGroup") as? String ?? "group.com.barya.ios"

    static var directory: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)?.appending(path: "Inbox", directoryHint: .isDirectory)
    }

    static func next() -> URL? {
        guard let directory else { return nil }
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.creationDateKey])) ?? []
        return files.filter { $0.pathExtension.lowercased() == "pdf" }.min { $0.lastPathComponent < $1.lastPathComponent }
    }

    #if DEBUG
    /// UI tests place a synthetic PDF in the inbox the way the Share Extension does.
    static func seedForTesting() {
        guard let source = ProcessInfo.processInfo.environment["BARYA_SHARED_STATEMENT"], let directory,
              !UserDefaults.standard.bool(forKey: "shared-statement-seeded") else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? FileManager.default.copyItem(at: URL(filePath: source), to: directory.appending(path: "0-synthetic.pdf"))
        UserDefaults.standard.set(true, forKey: "shared-statement-seeded")
    }
    #endif

    static func remove(_ url: URL) {
        guard let directory, url.standardizedFileURL.path.hasPrefix(directory.standardizedFileURL.path) else { return }
        try? FileManager.default.removeItem(at: url)
    }
}
