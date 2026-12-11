//
//  CSVDocumentImporter.swift
//  Finova
//
//  Getting the bytes. The one genuinely untestable part of the feature, kept as thin as possible.
//

import UIKit
import UniformTypeIdentifiers

struct LoadedFile {
    let displayName: String
    let byteCount: Int
    let sha256: String
    let data: Data
}

/// What the picker gave back. Several files can be picked at once: some banks export one month
/// per file. A file that cannot be read does not stop the others.
struct PickedFiles {
    let files: [LoadedFile]
    let failures: [(name: String, error: ImportError)]
}

@MainActor
final class CSVDocumentImporter: NSObject {

    /// 2.0 imports PDF statements only (Arthur, 2026-12-10): CSV and Excel were never tested against
    /// real bank exports. The picker offers only PDFs, and `load` checks the CONTENT too, so a file
    /// that is not really a PDF ends as `.pdfOnly`. The CSV/Excel engine stays for a later release.
    static let acceptedTypes: [UTType] = [.pdf]

    private var completion: ((Result<PickedFiles, ImportError>) -> Void)?

    /// `.failure` is only `.cancelled`. Read errors of single files come back in `failures`.
    func present(
        from presenter: UIViewController,
        completion: @escaping (Result<PickedFiles, ImportError>) -> Void
    ) {
        self.completion = completion

        // `asCopy: true` is the important argument. UIKit hands back a URL in our own container, so
        // there is no security-scoped resource to balance, and — the part that actually bites — an
        // iCloud Drive file that is not downloaded locally gets materialised by the system first.
        // With `asCopy: false` that same file reads as zero bytes with no error at all, which reaches
        // the user as "the import did nothing".
        let picker = UIDocumentPickerViewController(
            forOpeningContentTypes: Self.acceptedTypes, asCopy: true)
        picker.delegate = self
        picker.allowsMultipleSelection = true
        presenter.present(picker, animated: true)
    }
}

extension CSVDocumentImporter: UIDocumentPickerDelegate {

    func documentPicker(
        _ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]
    ) {
        guard !urls.isEmpty else {
            completion?(.failure(.cancelled))
            return
        }
        var files: [LoadedFile] = []
        var failures: [(name: String, error: ImportError)] = []
        for url in urls {
            switch Self.load(url) {
            case .success(let file): files.append(file)
            case .failure(let error): failures.append((url.lastPathComponent, error))
            }
        }
        completion?(.success(PickedFiles(files: files, failures: failures)))
    }

    private static func load(_ url: URL) -> Result<LoadedFile, ImportError> {
        do {
            let data = try Data(contentsOf: url)
            // Everything downstream works on `Data`; no URL escapes this type, so there is no
            // lifetime to get wrong.
            defer { try? FileManager.default.removeItem(at: url) }

            guard !data.isEmpty else { return .failure(.emptyFile) }
            guard data.count <= CSVImportEngine.maxFileBytes else {
                return .failure(.fileTooLarge(bytes: data.count, limit: CSVImportEngine.maxFileBytes))
            }
            if let error = PdfOnlyGate.check(data) { return .failure(error) }
            return .success(LoadedFile(
                displayName: url.lastPathComponent,
                byteCount: data.count,
                sha256: CSVImportEngine.sha256(of: data),
                data: data))
        } catch {
            logError("[Import] Could not read picked file: \(error)")
            return .failure(.cannotReadFile)
        }
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        completion?(.failure(.cancelled))
    }
}
