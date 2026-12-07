# tmp for Mac

A menu bar app that puts files and folders from this Mac online at
`tmp.mthan.dev` (or a throwaway `*.trycloudflare.com` URL) through a
Cloudflare tunnel, or just to devices on the same Wi-Fi. A Swift rewrite of the Go `tmp` CLI in the repo root.

```
make run      # build build/tmp.app (bundling your Homebrew cloudflared) and open it
make app      # build only
make install  # build, copy to /Applications/tmp.app and open it
make icon     # redraw AppIcon.icns after editing scripts/make-icon.swift
swift test    # server tests: real HTTP over spare ports, via curl
```

## How it fits together

- **`main.swift`**: starts the app in plain AppKit (no SwiftUI `App`, whose
  required scene would open as an empty window), plus the menu bar icon and
  popover (NSStatusItem/NSPopover, so the panel centres under the icon). The
  icon fills in when live, and takes dropped files.
- **`MenuBarIcon.swift`**: the menu bar glyph, the app icon's wormhole as three
  rings, drawn for each tunnel state (off, connecting, live, failed).
- **`Panel.swift`**: the popover UI (status card with the on/off switch, shared
  and recent lists) and its Settings page.
- **`Preview.swift`**, **`QRCode.swift`**: QuickLook thumbnails and previews;
  QR codes for each shared item's link.
- **`AppModel.swift`**: state, the local server on port 28080, and the
  `cloudflared` process (started by the switch, killed on quit).
- **`Activity.swift`**, **`ActivityPage.swift`**: the activity monitor. Each
  request's visitor (IP, country and Cloudflare data centre from the tunnel's
  `CF-*` headers), browser/device from the User-Agent, what they got, and live
  progress or how far into the file they got before stopping. In memory only,
  last 500 requests.
- **`LocalNetwork.swift`**: this Mac's Wi-Fi/Ethernet address, for Local
  network mode.
- **`HTTPServer.swift`**: a small dependency-free HTTP/1.1 server on
  Network.framework, loopback only, one request per connection, files streamed.
- **`Site.swift`**: what gets served. The top level always lists every
  shared file and folder (even just one); folders are browsable below it. Also
  byte ranges and the audio/video player page. It hides dotfiles inside shared
  folders and never follows a symlink out of one.
- **`Keychain.swift`**: the tunnel token, stored in the login Keychain.

## What it shares

The **Files | App** switch in the panel:

- **Files**: the shared list. The top level lists every item. With *Serve
  index.html instead of a listing* (Settings), folders with an `index.html`
  show it, and a single shared folder becomes the whole site at `/`, so
  static sites with absolute links work.
- **App**: everything is forwarded to an app on `localhost:<port>` (the CLI's
  `tmp 3000`). After the request head, bytes are piped both ways, so request
  bodies, streaming and WebSockets work. The app sees `Host: localhost:<port>`
  (dev servers like Vite reject unknown hosts); the public host is in
  `X-Forwarded-Host`. The panel shows whether anything is listening.

## Three ways to go live

Pick one in the status card, then flip the switch:

- **tmp.mthan.dev**: the named Cloudflare tunnel (needs the token, below).
- **Quick tunnel**: a random `*.trycloudflare.com` URL, no setup.
- **Local network**: no Cloudflare. The server opens to your network at
  `http://<this Mac's IP>:28080`, so phones and laptops on the same Wi-Fi can
  open it (scan the QR code). Switching off makes it loopback-only again.
  macOS may ask once to allow incoming connections.

## Setup

The named tunnel's Service URL in the Cloudflare dashboard must be
`http://localhost:28080`. Paste the tunnel token in ⋯ → Settings…; it's
passed to cloudflared through the environment, so it never shows in `ps`.

The app is signed ad hoc, so after each rebuild macOS may ask once whether
tmp can read its Keychain item: choose **Always Allow**.

**Launch at login** is in Settings. Install first (`make install`) so the
login item points at `/Applications/tmp.app` rather than a build folder.

## Not done yet

- Proper signing/notarisation (would end the Keychain and firewall prompts
  after each rebuild)
- Universal (Intel) build: the bundled cloudflared is Homebrew's arm64 binary

## License

MIT ([LICENSE](../LICENSE)). The bundled `cloudflared` is Apache-2.0
([licenses/cloudflared-LICENSE](licenses/cloudflared-LICENSE)); `make app`
copies both licenses into `Contents/Resources`.
