import Foundation
import Network
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct Peer: Identifiable, Hashable {
    let id: String          // Bonjour service name, e.g. "OpenStickers on Pixel 9"
    let endpoint: NWEndpoint
}

struct SentSticker: Identifiable {
    enum State: Equatable {
        case sending
        case added
        case duplicate
        case failed(String)
    }

    let id = UUID()
    var body: Data
    var headers: [String: String] = [:]
    var preview: UIImage?
    var label: String
    var info = ""
    var isAnimated = false
    var state: State
}

@MainActor
final class SendModel: ObservableObject {
    @Published var peers: [Peer] = []
    @Published var selectedPeerID: String?
    @Published var manualAddress: String = UserDefaults.standard.string(forKey: "manualAddress") ?? "" {
        didSet { UserDefaults.standard.set(manualAddress, forKey: "manualAddress") }
    }
    @Published var items: [SentSticker] = []
    @Published var notice: String?

    private var browser: NWBrowser?
    private let prepareQueue = DispatchQueue(label: "prepare", qos: .userInitiated)

    var addedCount: Int { items.filter { $0.state == .added }.count }

    // MARK: - Finding the Android phone

    func startBrowsing() {
        guard browser == nil else { return }
        let browser = NWBrowser(for: .bonjour(type: "_openstickers._tcp", domain: nil), using: .tcp)
        browser.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                switch state {
                case .waiting:
                    self?.notice = "Allow Local Network for StickerSend in Settings › Privacy & Security."
                case .failed(let error):
                    self?.notice = error.localizedDescription
                case .ready:
                    self?.notice = nil
                default:
                    break
                }
            }
        }
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let found: [Peer] = results.compactMap { result -> Peer? in
                if case let .service(name, _, _, _) = result.endpoint {
                    return Peer(id: name, endpoint: result.endpoint)
                }
                return nil
            }
            .sorted { $0.id < $1.id }
            Task { @MainActor in self?.updatePeers(found) }
        }
        browser.start(queue: .main)
        self.browser = browser
    }

    private func updatePeers(_ found: [Peer]) {
        peers = found
        if let selected = selectedPeerID, found.contains(where: { $0.id == selected }) { return }
        selectedPeerID = found.first?.id
    }

    var manualEndpoint: NWEndpoint? {
        var text = manualAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["http://", "https://"] where text.lowercased().hasPrefix(prefix) {
            text = String(text.dropFirst(prefix.count))
        }
        if let slash = text.firstIndex(of: "/") {
            text = String(text[..<slash])
        }
        let parts = text.split(separator: ":")
        guard parts.count == 2, !parts[0].isEmpty,
              let number = UInt16(parts[1]), let port = NWEndpoint.Port(rawValue: number)
        else { return nil }
        return .hostPort(host: NWEndpoint.Host(String(parts[0])), port: port)
    }

    var target: NWEndpoint? {
        if let id = selectedPeerID, let peer = peers.first(where: { $0.id == id }) {
            return peer.endpoint
        }
        return manualEndpoint
    }

    var targetName: String? {
        if let id = selectedPeerID, peers.contains(where: { $0.id == id }) { return id }
        return manualEndpoint == nil ? nil : manualAddress
    }

    // MARK: - Sending

    func send(_ data: Data, preview: UIImage?, label: String = "", source: String = "") {
        var item = SentSticker(body: data, preview: preview, label: label, state: .sending)
        item.info = source
        items.insert(item, at: 0)
        let id = item.id
        // Decode / convert off the main thread (live stickers can be ~100 frames)
        prepareQueue.async { [weak self] in
            let prepared = StickerAnalyzer.prepare(data)
            let details = StickerAnalyzer.describe(data)
            Task { @MainActor in
                if let i = self?.items.firstIndex(where: { $0.id == id }) {
                    let source = self?.items[i].info ?? ""
                    self?.items[i].info = source.isEmpty ? details : source + "\n" + details
                }
                self?.apply(prepared, to: id)
            }
        }
    }

    private func apply(_ prepared: PreparedSticker, to id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        if prepared.sendsOriginalSeparately, let rendition = prepared.rendition {
            // Apple original first, then the display copy; Android keeps both
            var body = prepared.original
            body.append(rendition)
            items[index].body = body
            items[index].headers = [
                "X-Original-Length": String(prepared.original.count),
                "X-Original-Type": prepared.originalType,
            ]
        } else if let rendition = prepared.rendition {
            items[index].body = rendition
        } else {
            items[index].body = prepared.original
        }
        if let preview = prepared.preview { items[index].preview = preview }
        if prepared.originalType != "bin" { items[index].label = prepared.label }
        items[index].isAnimated = prepared.isAnimated
        deliver(id)
    }

    func resend(_ item: SentSticker) {
        guard case .failed = item.state else { return }
        update(item.id, .sending)
        deliver(item.id)
    }

    private func deliver(_ id: UUID) {
        guard let item = items.first(where: { $0.id == id }) else { return }
        guard let target = target else {
            update(id, .failed("Android phone not found yet"))
            return
        }
        RawPost.send(item.body, to: target, headers: item.headers) { [weak self] result in
            Task { @MainActor in
                switch result {
                case .success(let reply):
                    self?.update(id, reply.added > 0 ? .added : (reply.ok ? .duplicate : .failed("Not accepted")))
                case .failure(let error):
                    self?.update(id, .failed(error.localizedDescription))
                }
            }
        }
    }

    private func update(_ id: UUID, _ state: SentSticker.State) {
        if let index = items.firstIndex(where: { $0.id == id }) {
            items[index].state = state
            // Only a failed sticker can be sent again; keeping the others would fill the memory in a big import
            if state == .added || state == .duplicate { items[index].body = Data() }
        }
    }

    // MARK: - Other ways in

    /// Long-press a sticker in Messages → Copy, then tap Paste here.
    func pasteFromClipboard() {
        let preferred = ["public.heics", "public.heic", "com.compuserve.gif", "public.png",
                         "org.webmproject.webp", "public.jpeg", "public.image"]
        var any = false
        for provider in UIPasteboard.general.itemProviders {
            guard let type = preferred.first(where: { provider.hasItemConformingToTypeIdentifier($0) }) else { continue }
            any = true
            provider.loadDataRepresentation(forTypeIdentifier: type) { data, _ in
                guard let data = data else { return }
                Task { @MainActor [weak self] in
                    self?.send(data, preview: UIImage(data: data))
                }
            }
        }
        notice = any ? nil : "No sticker on the clipboard. Long-press one in Messages and tap Copy."
    }

    /// Images or zips picked in the Files app, or whole folders (e.g. an unzipped Apple data export).
    /// Folders are searched recursively for sticker files; each is converted here, so live stickers stay animated.
    func importFiles(_ urls: [URL]) {
        var sent = 0
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue {
                sent += sendFolder(url)
            } else if let data = try? Data(contentsOf: url) {
                let isImage = UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) ?? false
                send(data, preview: isImage ? UIImage(data: data) : nil, label: url.pathExtension.uppercased())
                sent += 1
            }
        }
        notice = sent == 0 ? "No sticker files found there. Pick the folder that holds the .heics / .heic files." : nil
    }

    private static let stickerExtensions: Set<String> = ["heics", "heic", "png", "gif", "webp", "apng"]

    private func sendFolder(_ folder: URL) -> Int {
        guard let walker = FileManager.default.enumerator(
            at: folder,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        var files: [URL] = []
        for case let file as URL in walker {
            guard Self.stickerExtensions.contains(file.pathExtension.lowercased()) else { continue }
            let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values?.isRegularFile == true, (values?.fileSize ?? 0) < 20_000_000 else { continue }
            files.append(file)
        }
        // Live stickers first, so the important ones land even if you stop early
        files.sort { ($0.pathExtension.lowercased() == "heics" ? 0 : 1) < ($1.pathExtension.lowercased() == "heics" ? 0 : 1) }
        for file in files {
            // Mapped, not read: a whole export would not fit in memory
            if let data = try? Data(contentsOf: file, options: .mappedIfSafe) {
                send(data, preview: nil, label: file.pathExtension.uppercased())
            }
        }
        return files.count
    }
}
