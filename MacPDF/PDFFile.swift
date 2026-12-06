import PDFKit
import SwiftUI
import UniformTypeIdentifiers

/// A PDF on disk. Edits happen directly on `pdf`; saving writes its current state.
final class PDFFile: ReferenceFileDocument {
    static var readableContentTypes: [UTType] { [.pdf] }

    let pdf: PDFDocument
    /// Commits any edit still open in the window before the file is written.
    var willSave: (() -> Void)?

    /// Safety backup tracking: captures original bytes on file load and ensures a non-destructive
    /// backup is written to disk before the first save.
    private var originalData: Data?
    private var hasCreatedBackup = false

    /// File > New creates a single blank US Letter page.
    init() {
        pdf = PDFDocument()
        let page = PDFPage()
        page.setBounds(CGRect(x: 0, y: 0, width: 612, height: 792), for: .mediaBox)
        pdf.insert(page, at: 0)
    }

    init(pdf: PDFDocument) {
        self.pdf = pdf
    }

    convenience init(data: Data) throws {
        guard let doc = PDFDocument(data: data) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.init(pdf: doc)
        self.originalData = data
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents,
              let pdf = PDFDocument(data: data) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.pdf = pdf
        self.originalData = data
    }

    func snapshot(contentType: UTType) throws -> Data {
        // Saves and autosaves can run off the main thread, where touching the editor views or PDF
        // pages directly races with active user interaction.
        // Both the redaction check and serialization are performed atomically on the main thread
        // to prevent race conditions.
        if Thread.isMainThread {
            return try MainActor.assumeIsolated {
                try prepareAndSerializeSnapshot()
            }
        } else {
            // AppKit often calls this from a background thread while the main thread is parked
            // waiting for the save to finish. Hopping to main then deadlocks: the app freezes until
            // the wait times out and the autosave fails ("The document could not be autosaved").
            // So give main a short window; if it doesn't pick the work up, it is parked on this
            // save, nothing else can touch the document, and it is safe to serialize right here.
            let handoff = SnapshotHandoff()
            let sema = DispatchSemaphore(value: 0)
            var capturedData: Data?
            var capturedError: Error?

            DispatchQueue.main.async { [weak self] in
                guard handoff.claim() else { return }
                defer { sema.signal() }
                guard let self else { return }
                do {
                    capturedData = try MainActor.assumeIsolated {
                        try self.prepareAndSerializeSnapshot()
                    }
                } catch {
                    capturedError = error
                }
            }

            if sema.wait(timeout: .now() + .milliseconds(400)) == .timedOut {
                if handoff.claim() {
                    return try serializeWhileMainIsParked()
                }
                // Main picked it up at the last moment; let it finish (redaction burns take a few seconds).
                if sema.wait(timeout: .now() + .seconds(20)) == .timedOut {
                    throw CocoaError(.fileWriteUnknown, userInfo: [
                        NSLocalizedDescriptionKey: "Cannot save document: timed out waiting for document to prepare."
                    ])
                }
            }
            if let error = capturedError {
                throw error
            }
            guard let data = capturedData else {
                throw CocoaError(.fileWriteUnknown)
            }
            return data
        }
    }

    /// Used when the main thread is blocked waiting on this save, so open edits can't be committed.
    /// Still fails closed if a redaction mark hasn't been burned in yet.
    private func serializeWhileMainIsParked() throws -> Data {
        if hasPendingRedactions {
            throw CocoaError(.fileWriteUnknown, userInfo: [
                NSLocalizedDescriptionKey: "Cannot save document: pending redactions have not finished burning."
            ])
        }
        createSafetyBackupIfNeeded()
        guard let data = pdf.dataRepresentation() else {
            throw CocoaError(.fileWriteUnknown)
        }
        return data
    }

    @MainActor
    private func prepareAndSerializeSnapshot() throws -> Data {
        // 1. Commit open editor views and burn pending redactions synchronously
        willSave?()

        // 2. Fail-closed security check: If any pending redaction annotations remain unburned
        // (e.g. burn was cancelled or failed), refuse to write to disk.
        if hasPendingRedactions {
            throw CocoaError(.fileWriteUnknown, userInfo: [
                NSLocalizedDescriptionKey: "Cannot save document: pending redactions have not finished burning."
            ])
        }

        // 3. Non-destructive safety backup on first save
        createSafetyBackupIfNeeded()

        // 4. Serialize data on the main thread for consistency
        guard let data = pdf.dataRepresentation() else {
            throw CocoaError(.fileWriteUnknown)
        }
        return data
    }

    /// Preserves a timestamped copy of the original document in Caches before first save.
    private func createSafetyBackupIfNeeded() {
        guard !hasCreatedBackup, let original = originalData else { return }
        hasCreatedBackup = true
        let fm = FileManager.default
        let backupsDir = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MacPDF/Backups", isDirectory: true)
        try? fm.createDirectory(at: backupsDir, withIntermediateDirectories: true)
        let filename = "original-backup-\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString.prefix(8)).pdf"
        let backupURL = backupsDir.appendingPathComponent(filename)
        try? original.write(to: backupURL)
    }

    var hasPendingRedactions: Bool {
        for i in 0..<pdf.pageCount {
            if let page = pdf.page(at: i), page.annotations.contains(where: { $0.tag == .redaction }) {
                return true
            }
        }
        return false
    }

    func fileWrapper(snapshot: Data, configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: snapshot)
    }
}

/// Makes sure exactly one of the main-thread path and the background fallback writes the snapshot.
private final class SnapshotHandoff: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false

    func claim() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if claimed { return false }
        claimed = true
        return true
    }
}
