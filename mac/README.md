# tmp for Mac

A menu bar app that puts files and folders from this Mac online at
`tmp.mthan.dev` (or a throwaway `*.trycloudflare.com` URL) through a
Cloudflare tunnel, or just to devices on the same Wi-Fi. A Swift rewrite of the Go `tmp` CLI in the repo root.

```
make run     # build build/tmp.app (bundling your Homebrew cloudflared) and open it
make app     # build only
swift test   # server tests: real HTTP over a spare port, via curl
```

## How it fits together

- **`main.swift`**: starts the app in plain AppKit (no SwiftUI `App`, whose
  required scene would open as an empty window), plus the menu bar icon and
  popover (NSStatusItem/NSPopover, so the panel centres under the icon). The
  icon fills in when live, and takes dropped files.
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

## Not done yet

- Reverse proxy to a local port (`tmp 3000` in the CLI)
- `--index` (serve index.html instead of a listing)
- Launch at login, app icon, proper signing/notarisation
- Universal (Intel) build: the bundled cloudflared is Homebrew's arm64 binary
