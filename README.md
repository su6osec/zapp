<div align="center">
  <img src="Resources/Icons/ZappLogo.png" width="112" height="112" alt="Zapp app logo" />
  <h1>Zapp ⚡</h1>
  <p>
    <strong>Fast, private, native macOS screenshot, 60fps screen recording, Apple Vision OCR, and clipboard studio.</strong><br/>
    Built purely on Apple frameworks — zero bloat, zero subscriptions, and zero third-party dependencies.
  </p>
  <p>
    <a href="https://github.com/su6osec/zapp"><img src="https://img.shields.io/badge/platform-macOS%2014.0%2B-black" alt="Platform macOS 14.0+"/></a>
    <a href="https://github.com/su6osec/zapp"><img src="https://img.shields.io/badge/Apple%20Silicon-arm64-blue" alt="Apple Silicon arm64"/></a>
    <a href="https://github.com/su6osec/zapp/releases/latest"><img src="https://img.shields.io/badge/auto--update-GitHub%20Releases-indigo" alt="GitHub Releases"/></a>
    <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-green" alt="MIT License"/></a>
  </p>
  <p>
    <a href="https://github.com/su6osec/zapp/releases/latest">Download Zapp.dmg</a> •
    <a href="#preview">Preview</a> •
    <a href="#key-features">Features</a> •
    <a href="#default-keyboard-shortcuts">Shortcuts</a> •
    <a href="#building-from-source">Build from Source</a>
  </p>
</div>

---

## Preview

<div align="center">
  <img src="Resources/Preview/zapp-preview.gif" width="840" alt="Zapp macOS screenshot, annotation, slice cutout, screen recording, and studio preview" />
  <p>
    <a href="Resources/Preview/zapp-preview.mp4"><strong>Watch HD Preview Video (MP4)</strong></a> •
    <a href="https://github.com/su6osec/zapp/releases/latest"><strong>Download Latest Release</strong></a>
  </p>
</div>

---

Mac users shouldn't have to pay monthly subscriptions or install five separate heavy Electron apps just to take crisp annotated screenshots, record screen + microphone audio, copy text off an image, or grab something they copied 10 minutes ago. **Zapp** solves that frustration in a single ultra-lightweight native Swift/AppKit app powered purely by Apple frameworks (`AppKit`, `ScreenCaptureKit`, `AVFoundation`, `Vision`, `Accelerate`, `CoreImage`, `CryptoKit`, `AppIntents`).

---

## Why Zapp?

- **100% Free & Open Source (MIT):** No paywalls, no accounts, no license nags.
- **Private & On-Device:** All screenshots, Vision OCR indexing, and clipboard clips are saved strictly locally (`0700` permissions) on your Mac—zero cloud uploads, zero telemetry.
- **All-in-One Menu Bar Workflow:** Screenshot editor, 60fps MP4/GIF recorder with Face Cam, scrolling webpage stitcher, pixel/contrast inspector, and searchable clipboard history in one lightweight binary.
- **Built-In GitHub Auto-Updater:** Checks `su6osec/zapp` releases automatically, alerts you right in the menu bar (`Update available`), and updates in-place **without touching your saved history, shortcuts, or clipboard clips**.

---

## Key Features

### Screenshots & Precision Capture (`ScreenCaptureKit`)
- **Area Capture (`⌃⇧A`):** Instant display freeze with a floating Quick Action Bar (`Edit`, `⌘C` Copy, `⌘S` Save, `Pin`, `OCR`, `Scroll`, `Rec`), pixel-grid loupe (`L`), `10×` zoom (`Z`), slow-precision drag (`⌘`), 1:1 square lock (`⇧`), and `1px` `WASD`/Arrow nudging.
- **Window & Desktop UI Capture (`⌃⇧W` / `⌃⇧F`):** Captures windows cleanly with active colorful traffic lights (`red`, `yellow`, `green`), plus Dock, Menu Bar, Notification Center, and desktop widgets—or switch to shadowless trim, backdrop, or wallpaper framing.
- **Scrolling Capture (`⌃⇧S`):** Auto-scrolls and stitches long pages, docs, or chats seamlessly using `Accelerate/vDSP` row matching (up to 200,000px tall).
- **Floating Draggable Preview HUD:** Drag a screenshot thumbnail directly into Slack, Notes, Mail, or Finder—or click to annotate (`⌘C` / `⌘S` auto-hides the preview window cleanly after copy/save).

### Screen Recording & Trimming Studio (`⌃⇧R`)
- **Recording Source Pill (`⌃⇧R` / `⌘⇧R`):** Instant floating pill to choose **Fullscreen**, **Window**, or **Area**, plus mic, system audio, and Face Cam toggles before recording.
- **System Audio + Microphone Mixing:** Mixes your microphone cleanly alongside desktop audio into a single high-quality 60fps MP4 or animated GIF.
- **Floating Recording HUD (Excluded from Video):** Live timer, Pause/Resume, Mic Mute/Unmute, Live Screen Drawing (Pen, Highlighter, Shapes, Step Counters), Face Cam toggle, and Stop—automatically excluded from the final recording.
- **Top-Center Face Cam Bubble & Countdown:** Optional `Esc`-cancellable 3-2-1 countdown plus 8 webcam shapes (Circle, Squircle, Capsule, 16:9 Studio, Hexagon, Diamond, Arch, Blob). Starts centered cleanly right below the MacBook camera/notch, can be dragged anywhere on screen during recording, and automatically shuts off camera & mic when stopped.
- **Built-In Video Trimmer & Loop:** Trim start/end, change playback speed (`0.5×`–`2×`), toggle seamless **Loop** playback over the full or trimmed clip, grab any video frame to the editor, or export directly to MP4 / GIF.

### Clipboard Clips (`⌃⇧V`)
- **Universal Clip Capture:** Saves copied text, URLs, rich text, images (including Finder image files `.jpg`/`.png`/`.heic`), PDFs, and documents under clean filter tabs (`All`, `Text`, `Images`, `Docs`, `Pinned`).
- **One-Click & Keyboard Auto-Paste:** Press `↑`/`↓` + `↩` (or `⌘1`–`⌘9` quick slots, or `⌥↩` for stripped plain text) to restore and auto-paste straight back into your previous app.
- **Password Manager Protection:** Automatically detects `org.nspasteboard.ConcealedType` / `TransientType` and password managers (Apple Passwords, 1Password, Bitwarden, etc.)—skipping storage by default (or masking previews as `••••••••`) while keeping normal `⌘C → ⌘V` untouched.

### Native Vector Editor, Apple Vision OCR & Redaction
- **Vector Annotations:** Straight, curved, elbow, and **2-head arrows**, rectangles, ovals, variable-width freehand pen, highlighter, spotlight dimmer, numbered step counters, **Text with Pill BG & Pointer Tail**, keycap badges, edge-safe **3× Magnifier Lens**, **Pixel Ruler**, and **Undo All**.
- **Interactive Slice Cutout (`✂️`):** Select any region, move or resize corner/edge handles freely, and switch between **Cut Area**, **Horiz Band**, and **Vert Band** (`Clean Join` or `Torn Seam`) before confirming with **Cut ↵**.
- **Smart Editing & Color Inspection:** Non-destructive crop, multi-stop gradient backdrops + macOS window chrome, 90° rotate, whitespace auto-trim, subject background removal (`⌘⇧B`), always-on-top **Pinned Floating Windows**, and pixel color/WCAG/APCA contrast inspection (`Tab` copies HEX).
- **On-Device OCR & One-Click Auto-Redact:** Extract text & QR codes via Apple Vision (`⌃⇧O`) or automatically detect and pixelate emails, phone numbers, API keys (`sk-`, `AKIA`, `ghp_`), JWTs, and IPs.

---

## Default Keyboard Shortcuts

| Context | Shortcut | Action |
|---|---|---|
| Global | `⌃⇧A` | Capture Area |
| Global | `⌃⇧F` | Capture Fullscreen |
| Global | `⌃⇧W` | Capture Window |
| Global | `⌃⇧S` | Scrolling Capture |
| Global | `⌃⇧O` | Instant OCR & QR |
| Global | `⌃⇧R` | Quick Screen Record |
| Global | `⌃⇧V` | Clipboard Clips (`↑↓`, `↩`, `⌥↩`, `⌘1–9`) |
| Global | `⌃⇧C` | Color Eyedropper |
| Global | `⌃⇧H` | Capture Library & OCR Search |
| Global | `⌃⇧L` | Repeat Last Area |
| Global | `⌘⇧V` | Load Clipboard Image into Editor |

---

## Installation

1. Download **`Zapp.dmg`** or **`Zapp.zip`** from the [Latest GitHub Release](https://github.com/su6osec/zapp/releases/latest).
2. Drag **Zapp.app** to `/Applications` and launch it.
3. **First Launch (Gatekeeper Notice):** Because this open-source build is not signed with a paid Apple Developer ID or notarized by Apple, macOS will show *“Apple could not verify ‘Zapp’ is free of malware”* on first launch. Click **Done**, then go to **System Settings → Privacy & Security**, scroll down to **Security**, and click **Open Anyway**.
4. Complete the quick one-time Setup Guide to grant Screen Recording and Accessibility access (plus optional Camera/Microphone for Face Cam & voice recording).

---

## Building from Source

Requires **macOS 14.0+**, **Apple Silicon (`arm64`)**, and **Xcode**.

```bash
git clone https://github.com/su6osec/zapp.git
cd zapp

# Build Release app bundle
xcodebuild -project Zapp.xcodeproj -scheme Zapp -configuration Release build

# Package Zapp.dmg (and Zapp.zip)
chmod +x scripts/build_dmg.sh
./scripts/build_dmg.sh
```

---

## Privacy & License

- Zapp contains zero analytics, zero tracking SDKs, and makes zero network connections except optional update checks against `api.github.com/repos/su6osec/zapp/releases/latest`.
- Released under the **MIT License** — see [LICENSE](LICENSE).
