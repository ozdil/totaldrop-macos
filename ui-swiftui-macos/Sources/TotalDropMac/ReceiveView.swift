// SPDX-FileCopyrightText: 2026 The TotalDrop Contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Darwin
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
import Vision

/// Native macOS SwiftUI view for receiving files or inline text through `totaldrop-macos-ffi`.
public struct ReceiveView: View {
    @Bindable var model: MacAppModel
    @State private var isQRImagePickerPresented = false
    @State private var isStopConfirmPresented = false
    @State private var isQRDropTargeted = false

    public init(model: MacAppModel) {
        self.model = model
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(model.t("receiveTitle", fallback: "Receive files"))
                        .font(.title2.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                    Text(model.t("receiveCodeHelp", fallback: "Ask the sender for their code."))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                switch model.phase {
                case .connecting(let code):
                    connectingCard(code: code)
                case .offerPending(
                    _,
                    _,
                    _,
                    _,
                    let isText,
                    let headline,
                    let summaryLine,
                    let words,
                    let names,
                    let moreNamesLine,
                    let hasHiddenControls
                ):
                    offerCard(
                        isText: isText,
                        headline: headline,
                        summaryLine: summaryLine,
                        words: words,
                        names: names,
                        moreNamesLine: moreNamesLine,
                        hasHiddenControls: hasHiddenControls
                    )
                case .declining:
                    HStack(spacing: 12) {
                        ProgressView()
                        Text(model.t("receiveDecline", fallback: "Declining…"))
                            .font(.headline)
                        Spacer()
                    }
                    .padding(18)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                case .transferring(_, _, let percent, let percentText, let fractionText, _, let words):
                    receivingCard(
                        percent: percent,
                        percentText: percentText,
                        fractionText: fractionText,
                        words: words
                    )
                case .completed(
                    let summaryText,
                    let filesFailed,
                    let savedFolder,
                    let receivedText,
                    let sanitizedText,
                    let textShortened,
                    let textHadHiddenControls
                ):
                    completedCard(
                        summaryText: summaryText,
                        filesFailed: filesFailed,
                        savedFolder: savedFolder,
                        receivedText: receivedText,
                        sanitizedText: sanitizedText,
                        textShortened: textShortened,
                        textHadHiddenControls: textHadHiddenControls
                    )
                case .failed(let headline, let cause, let detail):
                    failedCard(headline: headline, cause: cause, detail: detail)
                default:
                    codeEntryCard
                }
            }
            .padding(24)
        }
        .dropDestination(for: URL.self) { items, _ in
            handleDroppedURLs(items)
        } isTargeted: { targeted in
            isQRDropTargeted = targeted && model.phase == .idle
        }
        .fileImporter(
            isPresented: $isQRImagePickerPresented,
            allowedContentTypes: [.image],
            allowsMultipleSelection: false
        ) { result in
            if case .success(let urls) = result, let imageURL = urls.first {
                readQRCode(from: imageURL)
            }
        }
        .alert(
            model.t("cancelTransferTitle", fallback: "Stop this transfer?"),
            isPresented: $isStopConfirmPresented
        ) {
            Button(model.t("keepGoing", fallback: "Keep going"), role: .cancel) {}
            Button(model.t("stop", fallback: "Stop"), role: .destructive) {
                model.stopActiveTransfer()
            }
        } message: {
            Text(model.t("cancelTransferBody", fallback: "The other side will be told the transfer stopped."))
        }
    }

    private func handleDroppedURLs(_ items: [URL]) -> Bool {
        guard model.phase == .idle else { return false }
        guard let imageURL = Self.firstSupportedQRImageURL(from: items) else {
            model.invalidateQRImports()
            model.transientBanner = model.t(
                "receiveQrNotFound",
                fallback: "There is no TotalDrop code in that image."
            )
            return false
        }
        readQRCode(from: imageURL)
        return true
    }

    private var codeEntryCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(model.t("receiveCodeLabel", fallback: "Code"))
                .font(.headline)
                .accessibilityAddTraits(.isHeader)

            HStack(spacing: 10) {
                QRDropAwareCodeField(
                    text: $model.receiveInputCode,
                    placeholder: model.t("receiveCodeHint", fallback: "7-harbor-rocket"),
                    accessibilityLabel: model.t("receiveCodeLabel", fallback: "Code"),
                    accessibilityHint: model.t("receiveCodeHelp", fallback: "Ask the sender for their code."),
                    onSubmit: {
                        model.startReceiveConnection()
                    },
                    onFileURLsDropped: { urls in
                        handleDroppedURLs(urls)
                    },
                    onDragTargetingChanged: { targeted in
                        isQRDropTargeted = targeted && model.phase == .idle
                    }
                )
                .frame(maxWidth: .infinity)
                .fixedSize(horizontal: false, vertical: true)

                Button {
                    model.invalidateQRImports()
                    if let pasted = NSPasteboard.general.string(forType: .string) {
                        let trimmed = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
                        if trimmed.isEmpty {
                            model.transientBanner = model.t(
                                "sendClipboardEmpty",
                                fallback: "The clipboard holds no text."
                            )
                        } else if let extracted = model.extractCodeFromClipboardText(pasted) {
                            model.transientBanner = nil
                            model.receiveInputCode = extracted
                        } else {
                            model.transientBanner = nil
                            model.receiveInputCode = trimmed
                        }
                    } else {
                        model.transientBanner = model.t(
                            "sendClipboardEmpty",
                            fallback: "The clipboard holds no text."
                        )
                    }
                } label: {
                    Label(model.t("receivePaste", fallback: "Paste"), systemImage: "doc.on.clipboard")
                }

                Button {
                    isQRImagePickerPresented = true
                } label: {
                    Label(model.t("receiveFromImage", fallback: "Read QR from image"), systemImage: "qrcode.viewfinder")
                }
            }

            HStack(spacing: 10) {
                Text(model.destinationDisplayPath)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Button {
                    model.chooseDestinationFolderWithPanel()
                } label: {
                    Image(systemName: "folder")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(model.t("chooseFolder", fallback: "Choose folder"))

                Spacer(minLength: 10)

                Button {
                    model.startReceiveConnection()
                } label: {
                    Text(model.t("receiveConnect", fallback: "Connect"))
                        .padding(.horizontal, 10)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(model.receiveInputCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(18)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(.regularMaterial)
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .strokeBorder(
                            isQRDropTargeted ? Color.accentColor : Color.clear,
                            style: StrokeStyle(lineWidth: 2, dash: [6])
                        )
                )
        )
    }

    private func connectingCard(code: String) -> some View {
        HStack(spacing: 14) {
            BeamDropMarkView(state: .active, size: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(model.t("receiveConnecting", fallback: "Connecting securely…"))
                    .font(.headline)
                Text(code)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .environment(\.layoutDirection, .leftToRight)
            }
            Spacer()
            Button(model.t("cancel", fallback: "Cancel"), role: .destructive) {
                model.stopActiveTransfer()
            }
        }
        .padding(18)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
    }

    private func offerCard(
        isText: Bool,
        headline: String,
        summaryLine: String,
        words: [String],
        names: [String],
        moreNamesLine: String?,
        hasHiddenControls: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(headline)
                .font(.title3.weight(.semibold))
                .accessibilityAddTraits(.isHeader)

            Text(summaryLine)
                .font(.subheadline)
                .foregroundStyle(.secondary)

            if isText {
                Text(model.t("receiveOfferTextNote", fallback: "The text is shown here, not saved."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                HStack(spacing: 8) {
                    Text(model.destinationDisplayPath)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Button(model.t("chooseFolder", fallback: "Choose folder")) {
                        model.chooseDestinationFolderWithPanel()
                    }
                    .controlSize(.small)
                }
            }

            verificationWordsBox(words: words)

            if hasHiddenControls {
                Label(
                    model.t("receiveTextHidden", fallback: "The text holds hidden characters, shown as U+…."),
                    systemImage: "exclamationmark.shield"
                )
                .font(.caption)
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
            }

            if !names.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(names.prefix(10), id: \.self) { item in
                        Text("• \(item)")
                            .font(.callout.monospaced())
                            .lineLimit(2)
                            .truncationMode(.middle)
                    }
                    if let more = moreNamesLine {
                        Text(more)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            HStack {
                Button(model.t("receiveDecline", fallback: "Decline"), role: .destructive) {
                    model.declinePendingOffer()
                }
                Spacer()
                Button(model.t("receiveAccept", fallback: "Accept")) {
                    model.acceptPendingOffer()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(18)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
    }

    private func receivingCard(
        percent: Int,
        percentText: String,
        fractionText: String,
        words: [String]
    ) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            if !words.isEmpty {
                verificationWordsBox(words: words)
            }

            HStack(spacing: 12) {
                BeamDropMarkView(state: .active, size: 26)
                ProgressView(value: Double(percent), total: 100.0) {
                    HStack {
                        Text(model.t("receiveReceiving", fallback: "Receiving"))
                        Spacer()
                        Text(fractionText.isEmpty ? percentText : "\(percentText) · \(fractionText)")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Button(model.t("stop", fallback: "Stop"), role: .destructive) {
                isStopConfirmPresented = true
            }
        }
        .padding(18)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
    }

    private func verificationWordsBox(words: [String]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(model.t("verificationTitle", fallback: "Verification words"))
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
            Text(words.joined(separator: " · "))
                .font(.headline.monospaced())
                .textSelection(.enabled)
                .environment(\.layoutDirection, .leftToRight)
            Text(model.t("verificationHint", fallback: "The other person sees the same four words. If they differ, stop."))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
    }

    private func completedCard(
        summaryText: String,
        filesFailed: Int,
        savedFolder: URL?,
        receivedText: String?,
        sanitizedText: String?,
        textShortened: Bool,
        textHadHiddenControls: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if filesFailed > 0 {
                Label(
                    model.t("errorOther", fallback: "Completed with errors"),
                    systemImage: "exclamationmark.triangle.fill"
                )
                .font(.title3.weight(.semibold))
                .foregroundStyle(.orange)
                .accessibilityAddTraits(.isHeader)
            } else {
                HStack(spacing: 10) {
                    BeamDropMarkView(state: .completed, size: 28)
                    Text(
                        receivedText != nil
                            ? model.t("receiveTextDone", fallback: "Text received and verified")
                            : model.t("receiveDone", fallback: "Received and verified")
                    )
                    .font(.title3.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                }
            }

            Text(summaryText)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if let display = sanitizedText ?? receivedText {
                if textHadHiddenControls {
                    Label(
                        model.t("receiveTextHidden", fallback: "The text holds hidden characters, shown as U+…. Copying gives the text exactly as it came."),
                        systemImage: "exclamationmark.shield"
                    )
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                }
                if textShortened {
                    Text(model.t("receiveTextShortened", fallback: "Only the beginning of the text is shown. Copy text copies all of it."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ScrollView {
                    Text(display)
                        .font(.body.monospaced())
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                }
                .frame(maxHeight: 180)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 8))
            }

            HStack {
                if let rawText = receivedText {
                    Button(model.t("copyText", fallback: "Copy text")) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(rawText, forType: .string)
                        model.transientBanner = model.t("textCopied", fallback: "Text copied")
                    }
                }
                if let folder = savedFolder {
                    Button(model.t("openFolder", fallback: "Open folder")) {
                        NSWorkspace.shared.activateFileViewerSelecting([folder])
                    }
                }
                Button(model.t("done", fallback: "Done")) {
                    model.receiveInputCode = ""
                    model.resetCompletedOrFailed()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(18)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
    }

    private func failedCard(headline: String, cause: String?, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(headline, systemImage: "exclamationmark.triangle.fill")
                .font(.headline)
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            if let cause {
                Text(cause)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
            DisclosureGroup(model.t("moreInfo", fallback: "Details")) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(
                        model.t(
                            "technicalDetail",
                            fallback: "Technical message in English, to include when you report a problem:"
                        )
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    Text(detail)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .environment(\.layoutDirection, .leftToRight)
                }
            }
            Button(model.t("tryAgain", fallback: "Try again")) {
                model.resetCompletedOrFailed()
            }
        }
        .padding(18)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
    }

    /// Upper bound on QR image bytes read into memory before Vision decoding (`20 MiB`).
    nonisolated static let maxQRImageBytes: Int = 20 * 1024 * 1024

    /// Upper bound on decoded QR image width or height in pixels (`8192 px`).
    nonisolated static let maxQRImageDimension: Int = 8_192

    /// Upper bound on total decoded QR image pixels (`width * height <= 16 MP`).
    nonisolated static let maxQRImagePixels: Int = 16 * 1024 * 1024

    /// Returns the first local regular image `file://` URL from a dropped or pasted URL list.
    /// Remote URLs, directories (including without a trailing slash), symlinks, and non-image
    /// extensions are rejected. Descriptor-based validation remains enforced in `readBoundedQRImageData`.
    nonisolated static func firstSupportedQRImageURL(from urls: [URL]) -> URL? {
        urls.first { url in
            guard url.isFileURL,
                  !url.path.isEmpty,
                  !url.hasDirectoryPath
            else {
                return false
            }
            var st = stat()
            if Darwin.lstat(url.path, &st) == 0,
               (st.st_mode & S_IFMT) != S_IFREG
            {
                return false
            }
            let ext = url.pathExtension.lowercased()
            guard !ext.isEmpty,
                  let type = UTType(filenameExtension: ext)
            else {
                return false
            }
            return type.conforms(to: .image)
        }
    }

    /// Reads all bytes from `fd` into memory while enforcing `maxBytes` inside the read loop.
    nonisolated static func readAllBytesBounded(
        fd: Int32,
        maxBytes: Int,
        reserveHint: Int = 0
    ) -> Data? {
        guard maxBytes > 0 else { return nil }
        var data = Data()
        if reserveHint > 0 {
            data.reserveCapacity(min(reserveHint, maxBytes))
        }
        var chunk = [UInt8](repeating: 0, count: 16_384)
        while true {
            let n: Int = chunk.withUnsafeMutableBytes { buf in
                guard let basePtr = buf.baseAddress else { return -1 }
                return Darwin.read(fd, basePtr, buf.count)
            }
            if n > 0 {
                if n > maxBytes - data.count {
                    return nil
                }
                data.append(contentsOf: chunk[0..<n])
            } else if n == 0 {
                break
            } else if Darwin.errno == EINTR {
                continue
            } else {
                return nil
            }
        }
        return data.isEmpty ? nil : data
    }

    /// Reads a local QR image once with `O_NOFOLLOW | O_NONBLOCK`, verifying via `fstat`
    /// that it is a non-empty regular file within `maxBytes`.
    nonisolated static func readBoundedQRImageData(
        from imageURL: URL,
        maxBytes: Int = maxQRImageBytes
    ) -> Data? {
        guard imageURL.isFileURL, maxBytes > 0 else { return nil }
        let fd = Darwin.open(imageURL.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        defer { _ = Darwin.close(fd) }

        var st = stat()
        guard Darwin.fstat(fd, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFREG,
              st.st_size > 0,
              st.st_size <= Int64(maxBytes)
        else {
            return nil
        }

        return readAllBytesBounded(fd: fd, maxBytes: maxBytes, reserveHint: Int(st.st_size))
    }

    /// Validates image dimensions via ImageIO metadata only (no pixel decoding)
    /// to reject decompression bombs before invoking Vision.
    nonisolated static func validateQRImageDimensions(
        data: Data,
        maxDimension: Int = maxQRImageDimension,
        maxPixels: Int = maxQRImagePixels
    ) -> Bool {
        guard !data.isEmpty, maxDimension > 0, maxPixels > 0 else { return false }
        let sourceOptions: [CFString: Any] = [
            kCGImageSourceShouldCache: false,
            kCGImageSourceShouldCacheImmediately: false,
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary),
              CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(
                  source,
                  0,
                  sourceOptions as CFDictionary
              ) as? [CFString: Any],
              let rawWidth = properties[kCGImagePropertyPixelWidth] as? NSNumber,
              let rawHeight = properties[kCGImagePropertyPixelHeight] as? NSNumber
        else {
            return false
        }
        let widthDouble = rawWidth.doubleValue
        let heightDouble = rawHeight.doubleValue
        guard widthDouble.isFinite,
              heightDouble.isFinite,
              widthDouble > 0,
              heightDouble > 0,
              widthDouble == widthDouble.rounded(.towardZero),
              heightDouble == heightDouble.rounded(.towardZero),
              widthDouble <= Double(maxDimension),
              heightDouble <= Double(maxDimension)
        else {
            return false
        }
        let width = Int(widthDouble)
        let height = Int(heightDouble)
        let (pixelCount, overflow) = width.multipliedReportingOverflow(by: height)
        return !overflow && pixelCount > 0 && pixelCount <= maxPixels
    }

    /// Decodes all QR payloads from `imageData` after validating header dimensions.
    nonisolated static func decodeQRPayloads(
        from imageData: Data,
        maxDimension: Int = maxQRImageDimension,
        maxPixels: Int = maxQRImagePixels
    ) -> [String] {
        guard !Task.isCancelled,
              validateQRImageDimensions(data: imageData, maxDimension: maxDimension, maxPixels: maxPixels),
              !Task.isCancelled
        else {
            return []
        }
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        let handler = VNImageRequestHandler(data: imageData, options: [:])
        do {
            try handler.perform([request])
            return request.results?.compactMap(\.payloadStringValue) ?? []
        } catch {
            return []
        }
    }

    private func readQRCode(from imageURL: URL) {
        guard model.phase == .idle else { return }
        let generation = model.beginQRImport()
        let capturedModel = model
        let decodeTask = Task.detached(priority: .userInitiated) { () -> Void in
            guard !Task.isCancelled else { return }
            let accessed = imageURL.startAccessingSecurityScopedResource()
            let imageData: Data?
            do {
                defer {
                    if accessed {
                        imageURL.stopAccessingSecurityScopedResource()
                    }
                }
                imageData = Self.readBoundedQRImageData(from: imageURL)
            }
            guard !Task.isCancelled else { return }
            guard let imageData else {
                await capturedModel.completeQRImport(generation: generation, payloads: [])
                return
            }
            let payloads = Self.decodeQRPayloads(from: imageData)
            guard !Task.isCancelled else { return }
            await capturedModel.completeQRImport(generation: generation, payloads: payloads)
        }
        capturedModel.registerQRImportTask(decodeTask, generation: generation)
    }
}

/// AppKit-backed single-line code input whose custom field editor routes dropped file URLs
/// to QR import instead of inserting dragged paths into the focused field.
@MainActor
private struct QRDropAwareCodeField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let accessibilityLabel: String
    let accessibilityHint: String
    let onSubmit: @MainActor () -> Void
    let onFileURLsDropped: @MainActor ([URL]) -> Bool
    let onDragTargetingChanged: @MainActor (Bool) -> Void

    static func hasFileURL(in pasteboard: NSPasteboard) -> Bool {
        pasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
    }

    static func readFileURLs(from pasteboard: NSPasteboard) -> [URL] {
        (pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text, onSubmit: onSubmit)
    }

    func makeNSView(context: Context) -> QRDropTextField {
        let field = QRDropTextField(frame: .zero)
        let customCell = QRDropTextFieldCell(textCell: "")
        field.cell = customCell
        field.delegate = context.coordinator
        field.isEditable = true
        field.isSelectable = true
        field.isBordered = true
        field.isBezeled = true
        field.bezelStyle = .roundedBezel
        field.usesSingleLineMode = true
        field.cell?.sendsActionOnEndEditing = false
        field.cell?.lineBreakMode = .byTruncatingTail
        field.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        field.alignment = .left
        field.userInterfaceLayoutDirection = .leftToRight
        field.placeholderString = placeholder
        field.stringValue = text
        field.setAccessibilityLabel(accessibilityLabel)
        field.setAccessibilityHelp(accessibilityHint)
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.setContentHuggingPriority(.required, for: .vertical)
        field.registerForDraggedTypes([.fileURL])
        field.onFileURLsDropped = onFileURLsDropped
        field.onDragTargetingChanged = onDragTargetingChanged
        customCell.onFileURLsDropped = onFileURLsDropped
        customCell.onDragTargetingChanged = onDragTargetingChanged
        return field
    }

    func updateNSView(_ nsView: QRDropTextField, context: Context) {
        context.coordinator.text = $text
        context.coordinator.onSubmit = onSubmit
        if nsView.stringValue != text {
            nsView.stringValue = text
        }
        if nsView.placeholderString != placeholder {
            nsView.placeholderString = placeholder
        }
        nsView.setAccessibilityLabel(accessibilityLabel)
        nsView.setAccessibilityHelp(accessibilityHint)
        nsView.onFileURLsDropped = onFileURLsDropped
        nsView.onDragTargetingChanged = onDragTargetingChanged
        if let customCell = nsView.cell as? QRDropTextFieldCell {
            customCell.onFileURLsDropped = onFileURLsDropped
            customCell.onDragTargetingChanged = onDragTargetingChanged
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var text: Binding<String>
        var onSubmit: @MainActor () -> Void

        init(text: Binding<String>, onSubmit: @escaping @MainActor () -> Void) {
            self.text = text
            self.onSubmit = onSubmit
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            if text.wrappedValue != field.stringValue {
                text.wrappedValue = field.stringValue
            }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                onSubmit()
                return true
            }
            return false
        }
    }
}

private final class QRDropFieldEditor: NSTextView {
    var onFileURLsDropped: (@MainActor ([URL]) -> Bool)?
    var onDragTargetingChanged: (@MainActor (Bool) -> Void)?

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        if QRDropAwareCodeField.hasFileURL(in: sender.draggingPasteboard) {
            onDragTargetingChanged?(true)
            return .copy
        }
        return super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        if QRDropAwareCodeField.hasFileURL(in: sender.draggingPasteboard) {
            return .copy
        }
        return super.draggingUpdated(sender)
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        onDragTargetingChanged?(false)
        super.draggingExited(sender)
    }

    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        if QRDropAwareCodeField.hasFileURL(in: sender.draggingPasteboard) {
            return true
        }
        return super.prepareForDragOperation(sender)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let urls = QRDropAwareCodeField.readFileURLs(from: sender.draggingPasteboard)
        if !urls.isEmpty {
            onDragTargetingChanged?(false)
            return onFileURLsDropped?(urls) ?? false
        }
        return super.performDragOperation(sender)
    }
}

private final class QRDropTextFieldCell: NSTextFieldCell {
    private var customFieldEditor: QRDropFieldEditor?

    var onFileURLsDropped: (@MainActor ([URL]) -> Bool)? {
        didSet { customFieldEditor?.onFileURLsDropped = onFileURLsDropped }
    }

    var onDragTargetingChanged: (@MainActor (Bool) -> Void)? {
        didSet { customFieldEditor?.onDragTargetingChanged = onDragTargetingChanged }
    }

    override func fieldEditor(for controlView: NSView) -> NSTextView? {
        if let existing = customFieldEditor {
            return existing
        }
        let editor = QRDropFieldEditor(frame: .zero)
        editor.isFieldEditor = true
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.isContinuousSpellCheckingEnabled = false
        editor.onFileURLsDropped = onFileURLsDropped
        editor.onDragTargetingChanged = onDragTargetingChanged
        editor.registerForDraggedTypes([.fileURL])
        customFieldEditor = editor
        return editor
    }
}

private final class QRDropTextField: NSTextField {
    var onFileURLsDropped: (@MainActor ([URL]) -> Bool)?
    var onDragTargetingChanged: (@MainActor (Bool) -> Void)?

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        if QRDropAwareCodeField.hasFileURL(in: sender.draggingPasteboard) {
            onDragTargetingChanged?(true)
            return .copy
        }
        return super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        if QRDropAwareCodeField.hasFileURL(in: sender.draggingPasteboard) {
            return .copy
        }
        return super.draggingUpdated(sender)
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        onDragTargetingChanged?(false)
        super.draggingExited(sender)
    }

    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        if QRDropAwareCodeField.hasFileURL(in: sender.draggingPasteboard) {
            return true
        }
        return super.prepareForDragOperation(sender)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let urls = QRDropAwareCodeField.readFileURLs(from: sender.draggingPasteboard)
        if !urls.isEmpty {
            onDragTargetingChanged?(false)
            return onFileURLsDropped?(urls) ?? false
        }
        return super.performDragOperation(sender)
    }
}
