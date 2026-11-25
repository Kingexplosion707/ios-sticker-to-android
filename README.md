# StickerSend

iPhone app that sends your iMessage stickers to OpenStickers on Android over Wi-Fi.

## Use
1. Android: OpenStickers › turn on **Receive from iPhone** (same Wi-Fi as the iPhone, keep the screen open).
2. iPhone: open StickerSend, allow Local Network. It finds the Android by itself.
3. Tap **Stickers** (or the box), switch to the emoji keyboard, open the Stickers tab and tap each sticker. Each one is sent as you tap.
   Also: **Paste** (long-press a sticker in Messages › Copy) and **Files** (images or Apple's data-export zip).

## Install: Mac with Xcode
    brew install xcodegen
    cd StickerSend && xcodegen generate && open StickerSend.xcodeproj
Pick your Apple ID team under Signing & Capabilities, plug in the iPhone, press Run.
A free Apple ID works; the app expires after 7 days, which is fine for a one-time transfer.

## Install: no Mac (Windows + Sideloadly)
Push this folder to a GitHub repo. The included Actions workflow builds `StickerSend.ipa`
(Actions tab › latest run › Artifacts). Install it with Sideloadly using your Apple ID.
