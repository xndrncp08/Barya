import UIKit
import UniformTypeIdentifiers

/// Receives a shared PDF and hands it to Barya through the App Group container.
/// The extension holds no credentials and makes no network requests.
final class ShareViewController: UIViewController {
    nonisolated static let group = Bundle.main.object(forInfoDictionaryKey: "BaryaAppGroup") as? String ?? "group.com.barya.ios"
    private let message = UILabel()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        let title = UILabel()
        title.text = "Barya"
        title.font = .preferredFont(forTextStyle: .title2)
        title.adjustsFontForContentSizeCategory = true
        title.accessibilityTraits = .header
        message.text = "Saving the statement…"
        message.font = .preferredFont(forTextStyle: .body)
        message.adjustsFontForContentSizeCategory = true
        message.numberOfLines = 0
        var configuration = UIButton.Configuration.filled()
        configuration.title = "Done"
        let done = UIButton(configuration: configuration, primaryAction: UIAction { [weak self] _ in
            self?.extensionContext?.completeRequest(returningItems: nil)
        })
        let stack = UIStackView(arrangedSubviews: [title, message, done])
        stack.axis = .vertical
        stack.spacing = 16
        stack.alignment = .fill
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.layoutMarginsGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: view.layoutMarginsGuide.trailingAnchor),
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 24)
        ])
        receive()
    }

    private func receive() {
        let providers = (extensionContext?.inputItems as? [NSExtensionItem] ?? []).flatMap { $0.attachments ?? [] }
        guard let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.pdf.identifier) }) else {
            message.text = "Barya imports PDF pay statements."
            return
        }
        _ = provider.loadFileRepresentation(forTypeIdentifier: UTType.pdf.identifier) { [weak self] url, _ in
            // The provided file is removed when this handler returns, so copy it here.
            let saved = url.map(Self.store) ?? false
            Task { @MainActor in
                self?.message.text = saved
                    ? "Saved. Open Barya to review this statement. The document stays on this device; Barya sends only its text to your Barya server."
                    : "Barya could not save this PDF. Choose a PDF under 20 MB."
            }
        }
    }

    nonisolated static func store(_ source: URL) -> Bool {
        let files = FileManager.default
        guard let container = files.containerURL(forSecurityApplicationGroupIdentifier: group),
              let size = try? source.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 20_000_000 else { return false }
        let inbox = container.appending(path: "Inbox", directoryHint: .isDirectory)
        let name = String(Int(Date.now.timeIntervalSince1970 * 1000)) + "-" + UUID().uuidString + ".pdf"
        do {
            try files.createDirectory(at: inbox, withIntermediateDirectories: true)
            try files.copyItem(at: source, to: inbox.appending(path: name))
            return true
        } catch {
            return false
        }
    }
}
