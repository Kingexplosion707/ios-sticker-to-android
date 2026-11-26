import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @EnvironmentObject private var model: SendModel
    @State private var showFiles = false
    @State private var showManual = false
    @State private var focusToken = 0
    @AppStorage("glyphMode2") private var glyphMode = true
    @State private var pickFolder = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    targetCard
                    catcher
                    actions
                    if let notice = model.notice {
                        Text(notice)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                    if !model.items.isEmpty {
                        sentGrid
                    }
                }
                .padding(16)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("StickerSend")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    if model.addedCount > 0 {
                        Text("\(model.addedCount) sent")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.green)
                    }
                }
            }
            .fileImporter(isPresented: $showFiles,
                          allowedContentTypes: pickFolder ? [.folder] : [.image, .zip],
                          allowsMultipleSelection: true) { result in
                if case .success(let urls) = result {
                    model.importFiles(urls)
                }
            }
        }
        .onAppear { model.startBrowsing() }
    }

    // MARK: - Where stickers go

    private var targetCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Image(systemName: model.target == nil ? "antenna.radiowaves.left.and.right" : "checkmark.circle.fill")
                    .font(.title2)
                    .foregroundStyle(model.target == nil ? Color.secondary : Color.green)
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.targetName ?? "Looking for your Android…")
                        .font(.headline)
                    Text(model.target == nil
                         ? "On Android: OpenStickers › Receive from iPhone. Same Wi-Fi."
                         : "Ready. Tap stickers below.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if model.target == nil {
                    ProgressView()
                }
            }
            if model.peers.count > 1 {
                Picker("Send to", selection: $model.selectedPeerID) {
                    ForEach(model.peers) { peer in
                        Text(peer.id).tag(Optional(peer.id))
                    }
                }
                .pickerStyle(.menu)
            }
            DisclosureGroup("Enter address manually", isExpanded: $showManual) {
                TextField("192.168.1.20:8765", text: $model.manualAddress)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .textFieldStyle(.roundedBorder)
                    .padding(.top, 6)
            }
            .font(.footnote)
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    // MARK: - Sticker box

    private var catcher: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Tap the box, switch to the emoji keyboard, open the Stickers tab and tap each sticker. Each one is sent as you tap.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            StickerCatcher(focusToken: focusToken, useGlyphs: glyphMode) { data, preview, info in
                model.send(data, preview: preview, source: info)
            }
            .id(glyphMode)
            .frame(height: 150)
            .overlay(
                RoundedRectangle(cornerRadius: 18)
                    .strokeBorder(style: StrokeStyle(lineWidth: 2, dash: [7, 5]))
                    .foregroundStyle(Color(.separator))
                    .allowsHitTesting(false)
            )
        }
    }

    private var actions: some View {
        VStack(alignment: .leading, spacing: 10) {
            actionButtons
            liveStickerTip
            Toggle(isOn: $glyphMode) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Keyboard compatibility").font(.subheadline)
                    Text("Keep on. Recent iOS only inserts keyboard stickers this way.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var actionButtons: some View {
        HStack(spacing: 8) {
            Button {
                focusToken += 1
            } label: {
                Label("Stickers", systemImage: "face.smiling")
            }
            .buttonStyle(.borderedProminent)

            Button {
                model.pasteFromClipboard()
            } label: {
                Label("Paste", systemImage: "doc.on.clipboard")
            }
            .buttonStyle(.bordered)

            Button {
                pickFolder = false
                showFiles = true
            } label: {
                Label("Files", systemImage: "doc")
            }
            .buttonStyle(.bordered)

            Button {
                pickFolder = true
                showFiles = true
            } label: {
                Label("Folder", systemImage: "folder")
            }
            .buttonStyle(.bordered)
        }
        .controlSize(.small)
    }

    // MARK: - History

    private var sentGrid: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let newest = model.items.first, !newest.label.isEmpty {
                Text("Last sticker: \(newest.label)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if case .failed(let message) = model.items.first?.state {
                Text("\(message) Tap a ! tile to retry.")
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 68), spacing: 8)], spacing: 8) {
                ForEach(model.items) { item in
                    tile(item)
                        .onTapGesture { model.resend(item) }
                        .contextMenu {
                            Button {
                                UIPasteboard.general.string = item.info
                            } label: {
                                Label("Copy details", systemImage: "doc.on.doc")
                            }
                            Text(item.info)
                        }
                }
            }
        }
    }

    private func tile(_ item: SentSticker) -> some View {
        ZStack(alignment: .bottomTrailing) {
            RoundedRectangle(cornerRadius: 14)
                .fill(Color(.secondarySystemGroupedBackground))
            Group {
                if let image = item.preview {
                    AnimatedImage(image: image)
                        .padding(6)
                } else {
                    Text(item.label.isEmpty ? "FILE" : item.label)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .opacity(item.state == .sending ? 0.45 : 1)
            badge(item.state)
                .padding(4)
        }
        .aspectRatio(1, contentMode: .fit)
        .overlay(alignment: .topLeading) {
            if item.isAnimated {
                Text("LIVE")
                    .font(.system(size: 9, weight: .bold))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(Color.green, in: Capsule())
                    .foregroundStyle(.white)
                    .padding(4)
            }
        }
    }

    @ViewBuilder
    private func badge(_ state: SentSticker.State) -> some View {
        switch state {
        case .sending:
            ProgressView().controlSize(.mini)
        case .added:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .duplicate:
            Image(systemName: "equal.circle.fill").foregroundStyle(.secondary)
        case .failed:
            Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red)
        }
    }

    private var liveStickerTip: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("Live (animated) stickers", systemImage: "sparkles")
                .font(.subheadline.weight(.semibold))
            Text("Long-press a sent sticker for its details. The keyboard only hands stickers to apps as stills. To send one animated, find it somewhere with a Share button (a sticker someone sent you in Messages, Photos or Files) and choose Share › Send to Android. It goes straight to OpenStickers.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
    }
}
