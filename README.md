# tmp [![macOS 14+](https://img.shields.io/badge/macOS-14%2B-8B5CF6?style=flat-square&logo=apple&logoColor=white)](#install) [![Swift 6](https://img.shields.io/badge/Swift-6-F05138?style=flat-square&logo=swift&logoColor=white)](Package.swift) [![MIT license](https://img.shields.io/badge/license-MIT-5B37C9?style=flat-square)](LICENSE)

<img src="docs/icon.png" alt="tmp" align="right" width="200" />

tmp is a menu bar app that puts files, folders or a local dev server from your Mac online in one click: on your own domain through a Cloudflare tunnel, on a throwaway `*.trycloudflare.com` link, or just to devices on the same Wi-Fi.

Drop files on the menu bar icon, flip the switch, send the link. Turn it off and the link is gone.

&nbsp;

## Features

- **Share anything**: files and folders (browsable, with previews, audio/video
  player and byte ranges), or a whole static site served from its `index.html`.
- **Share a dev server**: forward everything to `localhost:<port>`, WebSockets
  and streaming included.
- **Three ways online**: your own domain (named Cloudflare tunnel), a quick
  `*.trycloudflare.com` link with no setup, or your local network only.
- **QR codes** for every link, so phones are one scan away.
- **Activity**: who's downloading what, from where, and how far they got.
- **Lives in the menu bar**: drop files on the icon, pin the panel open, launch
  at login, and get told when a new release is out.

## Install

Download the latest `tmp.app` from [Releases](https://github.com/0xmthan/tmp/releases),
move it to Applications and open it. It needs macOS 14 or later on Apple
silicon.

Or build it yourself (needs Xcode's command line tools and
`brew install cloudflared`):

```
make install  # build, copy to /Applications/tmp.app and open it
```

## Going live

Pick a mode in the panel, then flip the switch:

- **Your domain**: a named Cloudflare tunnel. In the Cloudflare dashboard
  (Zero Trust › Networks › Tunnels), set the tunnel's Service URL to
  `http://localhost:28080`, then paste its token and hostname in Settings. The
  token is kept in your Keychain and never shows in `ps`.
- **Quick tunnel**: a random `*.trycloudflare.com` URL, no account needed.
- **Local network**: no Cloudflare. Phones and laptops on the same Wi-Fi open
  `http://<this Mac's IP>:28080` (scan the QR code). macOS may ask once to
  allow incoming connections.

The **Files | App** switch picks what's shared:

- **Files**: the shared list. The top level lists every item. With *Serve
  index.html instead of a listing* (Settings), folders with an `index.html`
  show it, and a single shared folder becomes the whole site at `/`, so static
  sites with absolute links work.
- **App**: everything is forwarded to an app on `localhost:<port>`. The app
  sees `Host: localhost:<port>` (dev servers like Vite reject unknown hosts);
  the public host is in `X-Forwarded-Host`.

Dotfiles inside shared folders stay hidden, and symlinks never lead out of a
shared folder.

## Development

```
make run      # build build/tmp.app (bundling your Homebrew cloudflared) and open it
make app      # build only
make icon     # redraw AppIcon.icns after editing scripts/make-icon.swift
swift test    # server tests: real HTTP over spare ports, via curl
```

The app is signed ad hoc, so after each rebuild macOS may ask once whether tmp
can read its Keychain item: choose **Always Allow**. Install before turning on
**Launch at login**, so the login item points at `/Applications/tmp.app`
rather than a build folder.

To release: raise `CFBundleShortVersionString` in `Info.plist`, `make app`,
zip `build/tmp.app` and attach it to a GitHub release tagged `v<version>`. The
app checks the latest release at launch and once a day.

## License

MIT, see [LICENSE](LICENSE). tmp bundles
[cloudflared](https://github.com/cloudflare/cloudflared), which is Apache-2.0
([its license](licenses/cloudflared-LICENSE)); `make app` copies both licenses
into `tmp.app/Contents/Resources`.
