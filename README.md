# DropSqueeze for macOS

DropSqueeze is a menu bar utility that compresses screenshots and recordings locally. It keeps source files intact and creates a sidecar output only when the result is smaller.

## Features

- Watches the clipboard for newly copied PNG, JPEG, HEIC, TIFF, WebP, and GIF images. It replaces the clipboard image only after successful compression and adds a private marker to prevent a processing loop. The previous clipboard image can be restored until the clipboard changes again.
- Handles Finder-copied image, MOV, MP4, and M4V file URLs automatically. The clipboard is changed to the compressed copies only when at least one copy was produced.
- Offers an opt-in clipboard collection bar for copied images and Finder files. It keeps up to 12 recent items in session memory, lets users put an item back on the clipboard, and does not write collection contents to disk.
- Watches user-authorized folders using security-scoped bookmarks. Each folder can select a built-in or saved compression profile in addition to its media, recursion, filename, size, and naming rules; the original file stays intact.
- Saves up to 20 reusable folder automation recipes combining watched media scope, recursion, filename and size filters, compression profiles, and output naming. Apply a recipe to another watched folder and save that folder rule to activate it.
- Shows a floating drop zone near the top edge while dragging. A free user can drop one file at a time; batch drops open the Pro purchase screen.
- Re-encodes PNG and TIFF without lossy quality changes; JPEG, HEIC, and WebP use adjustable quality. Static file images can be converted to JPEG, HEIC, PNG, or WebP; animated GIFs retain their frames and stay GIF. Image output can be resized to a maximum long edge, optionally fit a 0.1–5,000 MB size limit by adjusting quality and dimensions, and strip EXIF, GPS, and comments. PNG remains lossless; if a target cannot be met, the app reports that and keeps the source. Clipboard WebP and file WebP output have independent Pro settings and require a macOS image encoder that supports WebP.
- Converts MOV, MP4, and M4V using a selectable 720p or 1080p preset. Optional 10 MB, 25 MB, or custom 1–5,000 MB limits trigger lower-output retries and a final size check; the original stays in place if the target cannot be reached or the result is not smaller. When the Pro GIF rule is enabled, MOV files up to 15 seconds are converted to a GIF with at most 30 frames per second.
- Includes a video quick-edit workspace for selecting a clip range, exporting a configurable GIF (1–30 fps, up to 1,280 px), or extracting the selected audio to M4A. It uses the configured output folder and always keeps the source unchanged.
- Can show an optional completion notification with before/after sizes. Clipboard notifications include an undo action that restores the prior clipboard contents if nothing has replaced them since.
- Shows live video progress for manual jobs, expands dropped folders recursively, queues multiple files, and supports pause, stop, retry, and a per-file built-in or saved profile. Recent outputs offer Open or Reveal in Finder actions.
- Offers one-click compression scenes for balanced daily use, chat sharing, email attachments, web images, and high-detail archiving. WebP scene settings are Pro-gated; custom profiles can also be saved and reused.
- Lets users choose a persistent output folder for dropped, monitored, and Shortcuts files; by default, each result stays beside its source. The original remains unchanged in either mode.
- Provides a “压缩媒体文件” App Intents action for Shortcuts. Use it in a personal shortcut or a Finder Quick Action; it returns compressed copies and preserves the source files. Choose a saved profile or set image/video size limits. Free users can process one file per action; batch processing requires Pro.
- Pro can optimize embedded images in PDFs while retaining text and vector content. Encrypted and digitally signed PDFs are skipped, and the source is always preserved.
- Shows recent output, daily compression counts, total savings, and the current week's saved space. History is stored locally and can be cleared from Settings.
- Shows actual format, dimensions, video codec, frame rate, audio-track presence, or PDF page count in the before/after comparison when the source can be inspected.

## Free and Pro

- Free: up to 15 successful automatic image compressions and 3 successful automatic video compressions per day, plus manual one-file drops.
- Pro: no automatic daily quotas, batch drops, multiple monitored folders, Retina 2× downscaling, separate clipboard and file WebP output rules, MOV-to-GIF conversion, and PDF compression.
- StoreKit 2 supplies product availability, prices, and billing periods. The paywall displays localized names and descriptions for the two known products in the selected app language. The app uses these product identifiers:
  - `com.muzi.dropsqueeze.pro.annual` — auto-renewable annual subscription.
  - `com.muzi.dropsqueeze.pro.lifetime` — non-consumable lifetime purchase.
- Purchases are verified using StoreKit transactions. Restore uses `AppStore.sync()` and current entitlements; no payment credentials are handled by the app.

## Build

Open `DropSqueeze.xcodeproj`, select the `DropSqueeze` scheme, and build for macOS 13 or later. The project supports both Apple silicon and Intel Macs.

For a local purchase-flow check, select `DropSqueezeTests/Fixtures/Localization.storekit` under the scheme's Run options. It includes both products localized in all ten app languages (简体中文, 繁體中文, English, 日本語, 한국어, Deutsch, Français, Español, Italiano, Português (Brasil)); its prices are placeholders for testing only and do not set App Store prices. The checked-in scheme does not enable this fixture by default. For sandbox purchase testing, create and submit the products in App Store Connect first.

## Before App Store submission

1. Create the annual subscription group and the lifetime non-consumable product in App Store Connect. Set the localizations and prices there; the app intentionally does not hard-code prices.
2. Configure the App Store Connect privacy-policy URL and support contact. The in-app Settings screen includes a local privacy disclosure, but App Store listing metadata still needs a publicly accessible policy URL.
3. Configure the Developer Team, App Store provisioning, and distribution signing in Xcode. The checked-in target uses local ad-hoc signing for development; that identity cannot be submitted to the Mac App Store.
4. Complete sandbox purchase, restore, quota, folder-bookmark, and release smoke checks on supported macOS versions before submitting.

The App Store purchase sheet and product listing use App Store Connect metadata, independently of the app's language setting. Configure and verify all ten localizations for both products there:

| Language | Annual subscription | Lifetime purchase |
| --- | --- | --- |
| 简体中文 | Pro 年度订阅 | Pro 终身买断 |
| 繁體中文 | Pro 年度訂閱 | Pro 終身買斷 |
| English | Pro annual subscription | Pro lifetime purchase |
| 日本語 | Pro 年間サブスクリプション | Pro 買い切り |
| 한국어 | Pro 연간 구독 | Pro 평생 구매 |
| Deutsch | Pro-Jahresabonnement | Pro-Dauerkauf |
| Français | Abonnement annuel Pro | Achat définitif Pro |
| Español | Suscripción anual Pro | Compra de por vida Pro |
| Italiano | Abbonamento annuale Pro | Acquisto Pro a vita |
| Português (Brasil) | Assinatura anual Pro | Compra vitalícia Pro |

Suggested product descriptions:

| Language | Annual subscription | Lifetime purchase |
| --- | --- | --- |
| 简体中文 | 订阅期间享有全部 Pro 功能。 | 一次购买，永久享有全部 Pro 功能。 |
| 繁體中文 | 訂閱期間享有全部 Pro 功能。 | 一次購買，永久享有全部 Pro 功能。 |
| English | Enjoy all Pro features while subscribed. | Buy once and enjoy all Pro features for life. |
| 日本語 | サブスクリプション期間中はすべての Pro 機能を利用できます。 | 一度の購入ですべての Pro 機能を無期限に利用できます。 |
| 한국어 | 구독 기간 동안 모든 Pro 기능을 이용하세요. | 한 번 구매로 모든 Pro 기능을 평생 이용하세요. |
| Deutsch | Alle Pro-Funktionen während des Abonnements nutzen. | Einmal kaufen und alle Pro-Funktionen dauerhaft nutzen. |
| Français | Profitez de toutes les fonctionnalités Pro pendant votre abonnement. | Achetez une fois et profitez à vie de toutes les fonctionnalités Pro. |
| Español | Disfruta de todas las funciones Pro mientras dure la suscripción. | Compra una vez y disfruta de todas las funciones Pro de por vida. |
| Italiano | Usa tutte le funzionalità Pro durante l’abbonamento. | Acquista una volta e usa tutte le funzionalità Pro per sempre. |
| Português (Brasil) | Aproveite todos os recursos Pro durante a assinatura. | Compre uma vez e aproveite todos os recursos Pro para sempre. |

Configure the descriptions, subscription period, and prices in App Store Connect, then check the system purchase sheet in a sandbox account for each language. The locally bundled translations cannot change Apple's purchase sheet.

## Privacy and permissions

Media processing runs on the Mac. Clipboard content, source files, and compression history are not sent to a developer server. Clipboard monitoring and folder monitoring can be disabled in Settings. Folder access is granted by the user through `NSOpenPanel`; the app stores a security-scoped bookmark locally so access can be restored on later launches. StoreKit communicates with Apple for product and purchase state.

The app has no account system or analytics backend. Local preferences include monitoring toggles, input and output folder bookmarks, image and video settings, quota counters, history, and aggregate space-saved statistics.

## Finder Quick Action

Create a shortcut in the macOS Shortcuts app, set it to receive files from Finder, add the “压缩媒体文件” DropSqueeze action, choose a built-in scene or saved profile, and optionally set a video size limit or output location. Enable “Use as Quick Action” to run it from Finder. The action returns compressed copies and never replaces the selected files.
