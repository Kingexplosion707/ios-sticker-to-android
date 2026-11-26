import SwiftUI
import UIKit

/// A rich-text box. Stickers tapped from the emoji keyboard's Stickers tab are inserted here as
/// image attachments (or adaptive image glyphs on iOS 18+); each one is pulled out, handed to
/// `onSticker`, and the box is cleared so you can keep tapping.
struct StickerCatcher: UIViewRepresentable {
    /// Change this value to put the cursor in the box and bring up the keyboard.
    var focusToken: Int
    /// false: stickers arrive as image attachments (keeps live stickers animated).
    /// true: iOS 18+ "adaptive image glyph" mode, a fallback if attachments don't come through.
    var useGlyphs: Bool = false
    var onSticker: (Data, UIImage?, String) -> Void

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.allowsEditingTextAttributes = true
        if #available(iOS 18.0, *) {
            view.supportsAdaptiveImageGlyph = useGlyphs
        }
        view.font = .systemFont(ofSize: 44)
        view.backgroundColor = .secondarySystemGroupedBackground
        view.layer.cornerRadius = 18
        view.textContainerInset = UIEdgeInsets(top: 18, left: 14, bottom: 18, right: 14)
        view.autocorrectionType = .no
        view.spellCheckingType = .no
        view.smartInsertDeleteType = .no
        view.delegate = context.coordinator
        context.coordinator.resetTyping(view)
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.onSticker = onSticker
        if context.coordinator.lastFocusToken != focusToken {
            context.coordinator.lastFocusToken = focusToken
            DispatchQueue.main.async { view.becomeFirstResponder() }
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onSticker: onSticker, focusToken: focusToken)
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var onSticker: (Data, UIImage?, String) -> Void
        var lastFocusToken: Int

        init(onSticker: @escaping (Data, UIImage?, String) -> Void, focusToken: Int) {
            self.onSticker = onSticker
            self.lastFocusToken = focusToken
        }

        func resetTyping(_ view: UITextView) {
            view.typingAttributes = [.font: UIFont.systemFont(ofSize: 44), .foregroundColor: UIColor.label]
        }

        func textViewDidChange(_ view: UITextView) {
            guard let text = view.attributedText, text.length > 0 else { return }
            var found: [(Data, UIImage?, String)] = []

            text.enumerateAttributes(in: NSRange(location: 0, length: text.length)) { attributes, _, _ in
                if #available(iOS 18.0, *), let glyph = attributes[.adaptiveImageGlyph] as? NSAdaptiveImageGlyph {
                    let data = glyph.imageContent
                    found.append((data, UIImage(data: data), "glyph · \(glyph.contentDescription) · id \(glyph.contentIdentifier)"))
                    return
                }
                if let attachment = attributes[.attachment] as? NSTextAttachment,
                   let extracted = Coordinator.extract(attachment) {
                    found.append((extracted.0, extracted.1, "attachment · \(attachment.fileType ?? "no type")"))
                }
            }

            guard !found.isEmpty else { return }
            for (data, preview, info) in found {
                onSticker(data, preview, info)
            }
            view.attributedText = NSAttributedString()
            resetTyping(view)
        }

        /// Prefer the original bytes (keeps animated HEICS stickers animated); fall back to a rendered PNG.
        static func extract(_ attachment: NSTextAttachment) -> (Data, UIImage?)? {
            if let data = attachment.contents, !data.isEmpty {
                return (data, UIImage(data: data))
            }
            if let data = attachment.fileWrapper?.regularFileContents, !data.isEmpty {
                return (data, UIImage(data: data))
            }
            let image = attachment.image
                ?? attachment.image(forBounds: attachment.bounds, textContainer: nil, characterIndex: 0)
            if let image = image, let png = image.pngData() {
                return (png, image)
            }
            return nil
        }
    }
}
