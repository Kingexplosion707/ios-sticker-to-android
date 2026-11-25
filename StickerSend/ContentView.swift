import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @EnvironmentObject private var model: SendModel
    @State private var showFiles = false
    @State private var showManual = false
    @State private var focusToken = 0
    @AppStorage("glyphMode") private var glyphMode = false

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
                          allowedContentTypes: [.image, .zip],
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
            StickerCatcher(focusToken: focusToken, useGlyphs: glyphMode) { data, preview in
                model.send(data, preview: preview)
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
            Toggle(isOn: $glyphMode) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Compatibility mode").font(.subheadline)
                    Text("Only turn on if tapping a sticker does nothing. Live stickers arrive as stills in this mode.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var actionButtons: some View {
        HStack(spacing: 10) {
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
                showFiles = true
            } label: {
                Label("Files", systemImage: "folder")
            }
            .buttonStyle(.bordered)
        }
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
}
