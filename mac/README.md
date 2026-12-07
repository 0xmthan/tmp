# tmp for Mac

A menu bar app that puts files and folders from this Mac online at
`tmp.mthan.dev` (or a throwaway `*.trycloudflare.com` URL) through a
Cloudflare tunnel. A Swift rewrite of the Go `tmp` CLI in the repo root.

```
make run     # build build/tmp.app (bundling your Homebrew cloudflared) and open it
make app     # build only
swift test   # server tests: real HTTP over a spare port, via curl
```

## How it fits together

- **`TmpApp.swift`**: menu bar icon + popover (NSStatusItem/NSPopover, so the
  panel centres under the icon). The icon fills in when the tunnel is live.
- **`Panel.swift`**: the popover UI and its Settings page.
- **`AppModel.swift`**: state, the local server on port 28080, and the
  `cloudflared` process (started on Go live, killed on quit).
- **`HTTPServer.swift`**: a small dependency-free HTTP/1.1 server on
  Network.framework, loopback only, one request per connection, files streamed.
- **`Site.swift`**: what gets served. The top level always lists every
  shared file and folder (even just one); folders are browsable below it. Also
  byte ranges and the audio/video player page. It hides dotfiles inside shared
  folders and never follows a symlink out of one.
- **`Keychain.swift`**: the tunnel token, stored in the login Keychain.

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
