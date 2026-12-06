import PDFKit
import SwiftUI

struct ContentView: View {
    let file: PDFFile
    @StateObject private var model: DocumentModel
    @Environment(\.undoManager) private var undoManager
    @State private var needsPassword: Bool

    init(file: PDFFile, fileURL: URL?) {
        self.file = file
        let name = fileURL?.deletingPathExtension().lastPathComponent
        // SwiftUI calls this init again whenever it rebuilds the view (often with several tabs).
        // `StateObject(wrappedValue:)` only evaluates its argument once per window, so build the
        // model inside it: a model made eagerly here and then discarded still shared the PDF, burned
        // pending redactions behind the real model's back and left the window showing the old page.
        _model = StateObject(wrappedValue: {
            let model = DocumentModel(pdf: file.pdf)
            if let name { model.fileName = name }
            return model
        }())
        _needsPassword = State(initialValue: file.pdf.isLocked)
    }

    var body: some View {
        NavigationSplitView {
            SidebarView(model: model)
                .navigationSplitViewColumnWidth(min: 180, ideal: 240, max: 460)
        } detail: {
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    ModeBar(model: model)
                    Divider()
                    PDFKitView(pdfView: model.pdfView)
                        .overlay(alignment: .bottom) {
                            statusOverlay
                                .animation(.easeInOut(duration: 0.2), value: model.toast)
                                .animation(.easeInOut(duration: 0.2), value: model.tool)
                                .animation(.easeInOut(duration: 0.2), value: model.progress == nil)
                        }
                }

                if model.showStampSidebar {
                    HStack(spacing: 0) {
                        Divider()
                        StampSidebarView(model: model)
                    }
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            // The sidebar is toggled from several places without `withAnimation`, so its transition
            // never ran and the panel snapped in. Animating on the flag covers every caller.
            .animation(.spring(response: 0.32, dampingFraction: 0.9), value: model.showStampSidebar)
        }
        .alert(model.message ?? "", isPresented: Binding(
            get: { model.message != nil },
            set: { if !$0 { model.message = nil } }
        )) {}
        .toolbar { toolbar }
        .searchable(text: $model.searchText, placement: .toolbar, prompt: "Search")
        .onSubmit(of: .search) { model.showResult(model.resultIndex + 1) }
        .focusedSceneObject(model)
        .background(WindowTabbing())
        .onAppear { model.undoManager = undoManager }
        .onChange(of: undoManager) { _, manager in model.undoManager = manager }
        .onChange(of: model.textStyle) { _, _ in model.pdfView.applyEditorStyle() }
        .onAppear {
            file.willSave = { [weak model] in
                model?.pdfView.endInlineEdit()
                model?.burnAllPendingRedactionsSync()
            }
        }
        .onChange(of: model.tool) { _, tool in
            model.pdfView.endInlineEdit()
            model.pdfView.window?.invalidateCursorRects(for: model.pdfView)
            if tool != .image { model.pendingImage = nil }
            if tool != .image && tool != .editText { model.selectedImage = nil }
        }
        .sheet(item: $model.noteEdit) { edit in
            NoteEditor(edit: edit, model: model)
        }
        .sheet(isPresented: $model.showSignaturePad) {
            SignaturePad { model.tool = .signature }
        }
        .sheet(isPresented: $model.showClearMargins) {
            ClearMarginsSheet(model: model)
        }
        .sheet(isPresented: $model.showProfile) {
            ProfileSheet()
        }
        .sheet(isPresented: Binding(get: { model.formFills != nil }, set: { if !$0 { model.formFills = nil } })) {
            FormFillSheet(model: model, fills: model.formFills ?? [])
        }
        .sheet(isPresented: $model.showCleanCopy) {
            CleanCopySheet(model: model)
        }
        .sheet(isPresented: $model.showHeaderFooter) {
            HeaderFooterSheet(model: model)
        }
        .sheet(isPresented: Binding(get: { model.patientInfoMatches != nil },
                                    set: { if !$0 { model.patientInfoMatches = nil } })) {
            PatientInfoSheet(model: model, matches: model.patientInfoMatches ?? [])
        }
        .sheet(isPresented: $needsPassword) {
            PasswordSheet(pdf: file.pdf) {
                needsPassword = false
                model.pdfView.document = nil
                model.pdfView.document = file.pdf
            }
        }
    }

    @ViewBuilder
    private var statusOverlay: some View {
        if let progress = model.progress {
            ProgressView(value: progress.fraction) {
                Text("\(progress.title)… \(Int(progress.fraction * 100))%")
            }
            .frame(width: 260)
            .padding(12)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
            .padding(.bottom, 20)
            .transition(.opacity)
        } else if let toast = model.toast {
            Text(toast)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(.regularMaterial, in: Capsule())
                .padding(.bottom, 20)
                .transition(.opacity)
        } else if let hint = toolHint {
            Text(hint)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(.regularMaterial, in: Capsule())
                .padding(.horizontal, 16)
                .padding(.bottom, 20)
                .transition(.opacity)
        }
    }

    private var toolHint: String? {
        switch model.tool {
        case .redact: "Select text or drag a box to redact it. The content underneath is permanently removed."
        case .editText: "Click text to edit it, drag text or a picture to move it, or click empty space to add text. Esc cancels."
        case .image where model.pendingImage != nil: "Click or drag on the page to place the image."
        case .image: "Click an image to select it. Drag to move, drag a corner to resize, Delete to remove."
        case .link: "Drag a box over the area to link."
        case .crop: "Drag a box around the part to keep."
        case .snapshot: "Drag a box to copy that area as an image."
        case .distance: "Drag to measure a distance."
        case .area: "Drag a box to measure its area."
        case .signature: "Click where your signature goes."
        default: nil
        }
    }

    private var zoomLabel: String {
        "\(Int((model.scale * 100).rounded()))%"
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Menu(zoomLabel) {
                Button("Fit to Window") { model.setZoom(nil) }
                Divider()
                ForEach([0.5, 0.75, 1, 1.25, 1.5, 2, 3, 4], id: \.self) { factor in
                    Button("\(Int(factor * 100))%") { model.setZoom(factor) }
                }
            }
            .fixedSize()
            .help("Zoom")

            ControlGroup {
                Button { model.pdfView.zoomOut(nil) } label: { Image(systemName: "minus") }
                    .help("Zoom out")
                Button { model.pdfView.zoomIn(nil) } label: { Image(systemName: "plus") }
                    .help("Zoom in")
            }
        }

        ToolbarItem(placement: .principal) {
            ModePicker(model: model)
        }

        ToolbarItemGroup(placement: .primaryAction) {
            Text("\(model.currentPageIndex + 1) / \(model.pageCount)")
                .monospacedDigit()
                .foregroundStyle(.secondary)

            Menu {
                Section("Layout") {
                    Button("Single Page") { setDisplay(.singlePage) }
                    Button("Continuous Scroll") { setDisplay(.singlePageContinuous) }
                    Button("Two Pages") { setDisplay(.twoUp) }
                    Button("Two Pages, Continuous") { setDisplay(.twoUpContinuous) }
                }
                Section("Pages") {
                    Button("Insert Pages from File…") { model.insertPages() }
                    Button("Insert Blank Page") { model.insertBlankPage() }
                    Button("Rotate Left") { model.rotateCurrentPage(by: -90) }
                    Button("Rotate Right") { model.rotateCurrentPage(by: 90) }
                    Button("Delete Page", role: .destructive) { model.deleteCurrentPage() }
                        .disabled(model.pageCount < 2)
                }
            } label: {
                Image(systemName: "doc.on.doc")
            }
            .help("Layout and pages")
        }
    }

    private func setDisplay(_ mode: PDFDisplayMode) {
        model.pdfView.displayMode = mode
        model.pdfView.autoScales = true
    }
}


struct PDFKitView: NSViewRepresentable {
    let pdfView: MacPDFView
    func makeNSView(context: Context) -> MacPDFView { pdfView }
    func updateNSView(_ nsView: MacPDFView, context: Context) {}
}

/// Opens new documents as tabs in the existing window, like Safari and PDF Expert.
private struct WindowTabbing: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        TabbingView()
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}

private final class TabbingView: NSView {
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window = window else { return }
        window.tabbingIdentifier = "MacPDFDocumentWindow"
        window.tabbingMode = .preferred

        DispatchQueue.main.async { [weak window] in
            guard let currentWindow = window else { return }
            // Find another existing, visible MacPDF document window to tab into
            if let existingWindow = NSApp.windows.first(where: {
                $0 !== currentWindow &&
                $0.isVisible &&
                !$0.isMiniaturized &&
                !($0 is NSPanel) &&
                $0.tabbingIdentifier == "MacPDFDocumentWindow"
            }) {
                if !(existingWindow.tabbedWindows?.contains(currentWindow) ?? false) {
                    existingWindow.addTabbedWindow(currentWindow, ordered: .above)
                }
            } else {
                Self.enlargeIfSmall(currentWindow)
            }
        }
    }

    /// New windows open large enough to read a page comfortably: ~90% of the screen height,
    /// a width that fits a letter page plus the sidebar, centred. Windows the user has already
    /// made big are left alone.
    private static func enlargeIfSmall(_ window: NSWindow) {
        guard let visible = (window.screen ?? NSScreen.main)?.visibleFrame else { return }
        let height = (visible.height * 0.92).rounded()
        let width = min(visible.width * 0.92, max(1100, height * 1.15)).rounded()
        guard window.frame.width < width * 0.85 || window.frame.height < height * 0.85 else { return }
        let frame = NSRect(x: visible.midX - width / 2, y: visible.midY - height / 2, width: width, height: height)
        window.setFrame(frame, display: true, animate: false)
    }
}

private struct NoteEditor: View {
    let edit: NoteEdit
    @ObservedObject var model: DocumentModel
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Note").font(.headline)
            TextEditor(text: $text)
                .font(.body)
                .frame(width: 340, height: 160)
                .border(.separator)
            HStack {
                Button("Delete", role: .destructive) {
                    model.remove(edit.annotation)
                    dismiss()
                }
                Spacer()
                Button("Done") {
                    model.setContents(text, of: edit.annotation)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding()
        .onAppear { text = edit.annotation.contents ?? "" }
    }
}

private struct SignaturePad: View {
    let onSave: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var strokes: [[CGPoint]] = []
    private let size = CGSize(width: 420, height: 160)

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Draw your signature").font(.headline)
            Canvas { context, _ in
                for stroke in strokes where stroke.count > 1 {
                    var path = Path()
                    path.addLines(stroke)
                    context.stroke(path, with: .color(.primary),
                                   style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                }
            }
            .frame(width: size.width, height: size.height)
            .background(.background)
            .overlay(alignment: .bottom) {
                Rectangle().fill(.separator).frame(height: 1).padding(.horizontal, 24).padding(.bottom, 36)
            }
            .border(.separator)
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                let point = value.location
                if value.translation == .zero || strokes.isEmpty || value.startLocation == point {
                    strokes.append([point])
                } else {
                    strokes[strokes.count - 1].append(point)
                }
            })
            HStack {
                Button("Clear") { strokes = [] }
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Save & Place") {
                    if let ink = SignatureInk.fromPad(strokes, lineWidth: 2.5) { SignatureLibrary.add(ink) }
                    dismiss()
                    onSave()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(strokes.isEmpty)
            }
            Text("Then click where it goes on the page.").font(.caption).foregroundStyle(.secondary)
        }
        .padding()
    }
}

private struct PasswordSheet: View {
    let pdf: PDFDocument
    let onUnlock: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var password = ""
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("This PDF is password protected").font(.headline)
            SecureField("Password", text: $password)
                .frame(width: 280)
                .onSubmit(unlock)
            if failed {
                Text("Incorrect password").foregroundStyle(.red).font(.caption)
            }
            HStack {
                Button("Cancel") { dismiss() }
                Spacer()
                Button("Unlock", action: unlock).keyboardShortcut(.defaultAction)
            }
        }
        .padding()
    }

    private func unlock() {
        if pdf.unlock(withPassword: password) {
            onUnlock()
        } else {
            failed = true
        }
    }
}
