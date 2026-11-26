import Network
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// "Send to Android" in the iPhone share sheet: sends shared stickers/images straight to OpenStickers.
final class ShareViewController: UIViewController {
    private let model = ShareModel()

    override func viewDidLoad() {
        super.viewDidLoad()
        let root = ShareView(model: model) { [weak self] in self?.finish() }
        let host = UIHostingController(rootView: root)
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)

        model.onFinished = { [weak self] in self?.finish() }
        let items = (extensionContext?.inputItems as? [NSExtensionItem]) ?? []
        model.start(providers: items.flatMap { $0.attachments ?? [] })
    }

    private func finish() {
        extensionContext?.completeRequest(returningItems: nil)
    }
}

struct ShareItem: Identifiable {
    enum State: Equatable { case waiting, sending, added, duplicate, failed(String) }
    let id = UUID()
    var preview: UIImage?
    var label: String
    var state: State
}

@MainActor
final class ShareModel: ObservableObject {
    @Published var items: [ShareItem] = []
    @Published var status = "Looking for your Android…"
    @Published var targetName: String?
    @Published var done = false

    var onFinished: (() -> Void)?

    private var browser: NWBrowser?
    private var target: NWEndpoint?
    private var payloads: [(UUID, Data)] = []
    private var loading = 0
    private let workQueue = DispatchQueue(label: "share-work", qos: .userInitiated)
    private static let savedKey = "lastPeerName"

    func start(providers: [NSItemProvider]) {
        browse()
        load(providers)
        // Give up on discovery after a while so the sheet doesn't hang forever
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
            guard let self = self, self.target == nil, !self.done else { return }
            self.status = "Couldn't find your Android. On it: OpenStickers › Receive from iPhone, same Wi-Fi."
            self.markRemaining(.failed("No phone"))
            self.done = true
        }
    }

    // MARK: - Find OpenStickers

    private func browse() {
        let browser = NWBrowser(for: .bonjour(type: "_openstickers._tcp", domain: nil), using: .tcp)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let found: [(String, NWEndpoint)] = results.compactMap { result -> (String, NWEndpoint)? in
                if case let .service(name, _, _, _) = result.endpoint { return (name, result.endpoint) }
                return nil
            }
            Task { @MainActor in self?.choose(found) }
        }
        browser.stateUpdateHandler = { [weak self] state in
            if case .waiting = state {
                Task { @MainActor in
                    self?.status = "Allow Local Network for StickerSend in Settings › Privacy & Security."
                }
            }
        }
        browser.start(queue: .main)
        self.browser = browser
    }

    private func choose(_ found: [(String, NWEndpoint)]) {
        guard target == nil, !found.isEmpty else { return }
        let saved = UserDefaults.standard.string(forKey: Self.savedKey)
        let pick = found.first(where: { $0.0 == saved }) ?? found.sorted { $0.0 < $1.0 }[0]
        target = pick.1
        targetName = pick.0
        UserDefaults.standard.set(pick.0, forKey: Self.savedKey)
        browser?.cancel()
        status = "Sending to \(pick.0)"
        sendNext()
    }

    // MARK: - Read what was shared

    private func load(_ providers: [NSItemProvider]) {
        let preferred = ["public.heics", "public.heic", "com.compuserve.gif", "public.png",
                         "org.webmproject.webp", "public.jpeg", "public.image", "public.data"]
        for provider in providers {
            guard let type = preferred.first(where: { provider.registeredTypeIdentifiers.contains($0) })
                    ?? preferred.first(where: { provider.hasItemConformingToTypeIdentifier($0) })
            else { continue }
            let item = ShareItem(preview: nil, label: "", state: .waiting)
            items.append(item)
            loading += 1
            let id = item.id
            provider.loadDataRepresentation(forTypeIdentifier: type) { [weak self] data, _ in
                Task { @MainActor in
                    guard let self = self else { return }
                    self.loading -= 1
                    if let data = data {
                        self.payloads.append((id, data))
                    } else {
                        self.update(id) { $0.state = .failed("Couldn't read it") }
                    }
                    self.sendNext()
                }
            }
        }
        if items.isEmpty {
            status = "Nothing here StickerSend can send."
            done = true
        }
    }

    // MARK: - Send one at a time

    private var busy = false

    private func sendNext() {
        guard !busy, let target = target else { return }
        guard !payloads.isEmpty else {
            if loading == 0 { finishIfDone() }
            return
        }
        busy = true
        let (id, data) = payloads.removeFirst()
        update(id) { $0.state = .sending }
        workQueue.async { [weak self] in
            let prepared = StickerAnalyzer.prepare(data)
            var body = prepared.original
            var headers: [String: String] = [:]
            if prepared.sendsOriginalSeparately, let rendition = prepared.rendition {
                body.append(rendition)
                headers = ["X-Original-Length": String(prepared.original.count),
                           "X-Original-Type": prepared.originalType]
            } else if let rendition = prepared.rendition {
                body = rendition
            }
            Task { @MainActor in
                self?.update(id) {
                    $0.preview = prepared.preview
                    $0.label = prepared.originalType == "bin" ? "FILE" : prepared.label
                }
            }
            RawPost.send(body, to: target, headers: headers) { result in
                Task { @MainActor in
                    guard let self = self else { return }
                    switch result {
                    case .success(let reply):
                        self.update(id) { $0.state = reply.added > 0 ? .added : (reply.ok ? .duplicate : .failed("Not accepted")) }
                    case .failure(let error):
                        self.update(id) { $0.state = .failed(error.localizedDescription) }
                    }
                    self.busy = false
                    self.sendNext()
                }
            }
        }
    }

    private func finishIfDone() {
        guard !done, !items.isEmpty, !items.contains(where: { $0.state == .waiting || $0.state == .sending }) else { return }
        done = true
        let failed = items.filter { if case .failed = $0.state { return true }; return false }
        if failed.isEmpty {
            let added = items.filter { $0.state == .added }.count
            status = added > 0 ? "Sent \(added) to \(targetName ?? "Android")" : "Already on your Android"
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in self?.onFinished?() }
        } else if case .failed(let message) = failed[0].state {
            status = message
        }
    }

    private func markRemaining(_ state: ShareItem.State) {
        for i in items.indices where items[i].state == .waiting || items[i].state == .sending {
            items[i].state = state
        }
    }

    private func update(_ id: UUID, _ change: (inout ShareItem) -> Void) {
        if let i = items.firstIndex(where: { $0.id == id }) { change(&items[i]) }
    }
}

struct ShareView: View {
    @ObservedObject var model: ShareModel
    let close: () -> Void

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 10) {
                    if !model.done { ProgressView() }
                    Text(model.status)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 72), spacing: 10)], spacing: 10) {
                        ForEach(model.items) { item in
                            tile(item)
                        }
                    }
                }
            }
            .padding(16)
            .navigationTitle("Send to Android")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(model.done ? "Done" : "Close", action: close)
                }
            }
        }
    }

    private func tile(_ item: ShareItem) -> some View {
        ZStack(alignment: .bottomTrailing) {
            RoundedRectangle(cornerRadius: 14).fill(Color(.secondarySystemBackground))
            if let image = item.preview {
                Image(uiImage: image).resizable().scaledToFit().padding(6)
            } else {
                Text(item.label.isEmpty ? "…" : item.label)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Group {
                switch item.state {
                case .waiting, .sending: ProgressView().controlSize(.mini)
                case .added: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                case .duplicate: Image(systemName: "equal.circle.fill").foregroundStyle(.secondary)
                case .failed: Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red)
                }
            }
            .padding(4)
        }
        .aspectRatio(1, contentMode: .fit)
        .overlay(alignment: .topLeading) {
            if item.label.hasPrefix("LIVE") {
                Text("LIVE")
                    .font(.system(size: 9, weight: .bold))
                    .padding(.horizontal, 5).padding(.vertical, 2)
                    .background(Color.green, in: Capsule())
                    .foregroundStyle(.white)
                    .padding(4)
            }
        }
    }
}
