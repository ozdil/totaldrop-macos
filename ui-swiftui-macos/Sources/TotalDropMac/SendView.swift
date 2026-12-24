// SPDX-FileCopyrightText: 2026 The TotalDrop Contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import CoreImage.CIFilterBuiltins
import SwiftUI
import UniformTypeIdentifiers

/// Native macOS SwiftUI view for picking files or text, generating a real transfer code
/// via `totaldrop-macos-ffi`, sharing Universal Links / QR codes, verifying the 4 words,
/// and tracking live encrypted transfer progress.
public struct SendView: View {
    @Bindable var model: MacAppModel
    @State private var isDropTargeted = false
    @State private var isFileImporterPresented = false
    @State private var isStopConfirmPresented = false

    public init(model: MacAppModel) {
        self.model = model
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                headerRow

                switch model.phase {
                case .preparing:
                    preparingCard
                case .waitingForReceiver(let code, let universalLink, let shareMessage):
                    waitingCard(code: code, universalLink: universalLink, shareMessage: shareMessage)
                case .waitingForAccept(let words):
                    waitingAcceptCard(words: words)
                case .transferring(_, _, let percent, let percentText, let fractionText, _, let words):
                    transferringCard(
                        percent: percent,
                        percentText: percentText,
                        fractionText: fractionText,
                        words: words
                    )
                case .completed(let summaryText, let filesFailed, _, _, _, _, _):
                    completedCard(summaryText: summaryText, filesFailed: filesFailed)
                case .failed(let headline, let cause, let detail):
                    failedCard(headline: headline, cause: cause, detail: detail)
                default:
                    selectionCard
                }
            }
            .padding(24)
        }
        .dropDestination(for: URL.self) { items, _ in
            model.addSharedFileURLs(items, verifyOnDisk: true)
            return true
        } isTargeted: { targeted in
            isDropTargeted = targeted
        }
        .fileImporter(
            isPresented: $isFileImporterPresented,
            allowedContentTypes: [.item, .folder],
            allowsMultipleSelection: true
        ) { result in
            if case .success(let urls) = result {
                model.addSharedFileURLs(urls, verifyOnDisk: true, securityScoped: true)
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

    private var headerRow: some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(
                    model.sendTextMode
                        ? model.t("sendText", fallback: "Send text")
                        : model.t("sendTitle", fallback: "Send files")
                )
                .font(.title2.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
                Text(
                    model.t(
                        "sameNetworkNote",
                        fallback: "Works across the internet. When the devices cannot reach each other directly, the encrypted transfer goes through the relay, which cannot read it."
                    )
                )
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            Picker(
                model.t("homeSendTitle", fallback: "Send"),
                selection: $model.sendTextMode
            ) {
                Text(model.t("sendTitle", fallback: "Send files")).tag(false)
                Text(model.t("sendText", fallback: "Send text")).tag(true)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .fixedSize()
            .disabled(model.phase.isBusy)
        }
    }

    private var preparingCard: some View {
        HStack(spacing: 14) {
            BeamDropMarkView(state: .active, size: 28)
            Text(model.t("sendPreparing", fallback: "Preparing your files…"))
                .font(.headline)
            Spacer()
            Button(model.t("cancel", fallback: "Cancel"), role: .destructive) {
                model.stopActiveTransfer()
            }
        }
        .padding(18)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
    }

    private var selectionCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            if model.sendTextMode {
                textSelectionEditor
            } else {
                dropZone
                if !model.selectedFiles.isEmpty {
                    fileList
                }
            }

            Toggle(isOn: $model.strongerCode) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.t("sendStrongCode", fallback: "Stronger code"))
                    Text(model.t("sendStrongCodeHint", fallback: "Three words instead of two: much harder to guess"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            HStack {
                if !model.sendTextMode {
                    Button {
                        isFileImporterPresented = true
                    } label: {
                        Label(model.t("sendAddFiles", fallback: "Add files"), systemImage: "plus")
                    }
                } else {
                    Button {
                        model.loadClipboardIntoSendText()
                    } label: {
                        Label(model.t("sendClipboard", fallback: "Send clipboard"), systemImage: "doc.on.clipboard")
                    }
                }
                Spacer()
                Button {
                    model.beginSend()
                } label: {
                    Text(model.t("sendCreateCode", fallback: "Create code"))
                        .padding(.horizontal, 8)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(!model.canStartSend)
            }
        }
    }

    private var textSelectionEditor: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .topLeading) {
                TextEditor(text: $model.textPayload)
                    .font(.body.monospaced())
                    .frame(minHeight: 160)
                    .padding(8)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                    .accessibilityLabel(model.t("sendText", fallback: "Send text"))
                    .accessibilityHint(model.t("sendTextHint", fallback: "Type or paste the text to send"))

                if model.textPayload.isEmpty {
                    Text(model.t("sendTextHint", fallback: "Type or paste the text to send"))
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 16)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }

            if let check = model.sendTextCheck {
                if let tooLongMsg = check.tooLongMessage {
                    Label(tooLongMsg, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let hiddenMsg = check.hiddenControlsMessage {
                    Label(hiddenMsg, systemImage: "exclamationmark.shield")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let shortMsg = check.shortenedMessage {
                    Text(shortMsg)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var dropZone: some View {
        VStack(spacing: 10) {
            Image(systemName: "arrow.up.doc.on.clipboard")
                .font(.system(size: 30))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(
                model.selectedFiles.isEmpty
                    ? model.t("sendEmpty", fallback: "Nothing selected yet")
                    : (model.selectionSummaryText.isEmpty
                        ? model.t("sendTitle", fallback: "Send files")
                        : model.selectionSummaryText)
            )
            .font(.headline)
            Text(
                model.selectedFiles.isEmpty
                    ? model.t("sendEmptyHint", fallback: "Add the files you want to send. The receiver gets exactly these, nothing else.")
                    : model.t("sendDropHint", fallback: "You can also drag files onto this window.")
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, minHeight: 130)
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(.regularMaterial)
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .strokeBorder(
                            isDropTargeted ? Color.accentColor : Color.secondary.opacity(0.25),
                            style: StrokeStyle(lineWidth: isDropTargeted ? 2 : 1, dash: [6])
                        )
                )
        )
    }

    private var fileList: some View {
        VStack(spacing: 6) {
            ForEach(model.selectedFiles, id: \.self) { url in
                let safeName = model.displaySafeFilename(url.lastPathComponent.precomposedStringWithCanonicalMapping)
                HStack {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                        .resizable()
                        .frame(width: 20, height: 20)
                        .accessibilityHidden(true)
                    Text(safeName)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Button(role: .destructive) {
                        model.removeSelectedFile(url)
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(model.t("sendRemove", fallback: "Remove")) \(safeName)")
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 8))
            }
        }
    }

    private func waitingCard(code: String, universalLink: String, shareMessage: String) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(model.t("sendYourCode", fallback: "Your code"))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)

            HStack(alignment: .center, spacing: 20) {
                VStack(alignment: .leading, spacing: 10) {
                    Text(code)
                        .font(.system(size: 28, weight: .semibold, design: .monospaced))
                        .textSelection(.enabled)
                        .environment(\.layoutDirection, .leftToRight)

                    Text(model.t("sendCodeHint", fallback: "On the other device, open TotalDrop, tap Receive and enter this code."))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: 10) {
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(code, forType: .string)
                            model.transientBanner = model.t("sendCopied", fallback: "Code copied")
                        } label: {
                            Label(model.t("sendCopy", fallback: "Copy"), systemImage: "doc.on.doc")
                        }

                        if let shareURL = URL(string: universalLink) {
                            ShareLink(
                                item: shareURL,
                                message: Text(shareMessage.isEmpty ? code : shareMessage)
                            ) {
                                Label(model.t("sendShare", fallback: "Share"), systemImage: "square.and.arrow.up")
                            }
                        }

                        Button(model.t("cancel", fallback: "Cancel"), role: .destructive) {
                            model.stopActiveTransfer()
                        }
                    }
                }
                Spacer(minLength: 12)
                if let qrImage = Self.makeQRCodeImage(from: universalLink) {
                    VStack(spacing: 6) {
                        Image(nsImage: qrImage)
                            .interpolation(.none)
                            .resizable()
                            .frame(width: 132, height: 132)
                            .padding(8)
                            .background(.white, in: RoundedRectangle(cornerRadius: 10))
                            .accessibilityLabel("\(model.t("sendYourCode", fallback: "Your code")): \(code)")
                        Text(model.t("sendQrHint", fallback: "Or scan this code with the other device's camera."))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 160)
                    }
                }
            }
            .padding(18)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))

            HStack(spacing: 10) {
                BeamDropMarkView(state: .resting, size: 20)
                Text(model.t("sendWaiting", fallback: "Waiting for the receiver…"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func waitingAcceptCard(words: [String]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            verificationWordsBox(words: words)

            HStack(spacing: 10) {
                BeamDropMarkView(state: .resting, size: 22)
                Text(model.t("sendWaitingAccept", fallback: "Check the words, then wait for the receiver to accept."))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Button(model.t("stop", fallback: "Stop"), role: .destructive) {
                isStopConfirmPresented = true
            }
        }
        .padding(18)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
    }

    private func transferringCard(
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
                        Text(model.t("sendSending", fallback: "Sending"))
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

    private func completedCard(summaryText: String, filesFailed: Int) -> some View {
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
                    Text(model.t("sendDone", fallback: "Sent and verified"))
                        .font(.title3.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                }
            }
            Text(summaryText)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button(model.t("done", fallback: "Done")) {
                model.clearSelectedFiles()
                model.textPayload = ""
                model.resetCompletedOrFailed()
            }
            .buttonStyle(.borderedProminent)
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

    static func makeQRCodeImage(from payload: String) -> NSImage? {
        let context = CIContext()
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(payload.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 6, y: 6))
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: scaled.extent.width, height: scaled.extent.height))
    }
}
