# tmp [![macOS 14+](https://img.shields.io/badge/macOS-14%2B-8B5CF6?style=flat-square&logo=apple&logoColor=white)](#install) [![Swift 6](https://img.shields.io/badge/Swift-6-F05138?style=flat-square&logo=swift&logoColor=white)](Package.swift) [![MIT license](https://img.shields.io/badge/license-MIT-5B37C9?style=flat-square)](LICENSE)

<img src="docs/icon.png" alt="tmp" align="right" width="200" />

tmp is a menu bar app that puts files, folders or a local dev server from your Mac online in one click: on your own domain through a Cloudflare tunnel, on a throwaway `*.trycloudflare.com` link, or just to devices on the same Wi-Fi.

Drop files on the menu bar icon, flip the switch, send the link. Turn it off and the link is gone.

<br clear="right" />

<img src="docs/panel.png" alt="The tmp panel in dark mode: live on tmp.mthan.dev, sharing a pitch deck, a poster, a track and a folder" align="right" width="300" />

### Share in one click

**Files and folders.** Drop them on the menu bar icon. Folders are browsable,
images and PDFs get previews, audio and video play in the browser, and a folder
with an `index.html` can be served as a whole static site.

**A local port.** Switch to Port and everything is forwarded to
`localhost:<port>`, like a dev server, WebSockets and streaming included.

**Private links.** New shares aren't listed at your domain, so nobody can
find them by visiting it. Each one gets its own link with a long random code
in it; flip the lock to list it publicly instead.

**Three ways online.** Your own domain through a named Cloudflare tunnel, a
quick `*.trycloudflare.com` link with no setup, or only your local network.

**Made for the menu bar.** Copy the link or show its QR code, pin the panel
open, launch at login, and get told when a new release is out.

<br clear="right" />

&nbsp;

<img src="docs/activity.png" alt="The Activity page: an iPhone in Turkey 42% through a download, and a likely bot from the US probing for .env" align="right" width="300" />

### See who's downloading

**Every visitor.** Grouped by IP, with their country, device and browser, and
the Cloudflare data centre they came through.

**Live progress.** How far into each file they are and how fast it's going,
or how far they got before they stopped.

**Bots, flagged.** Scanners posing as browsers and probing for things like
`.env` get a *Likely bot* tag, so you know which traffic is real.

**Stays on your Mac.** The last 500 requests are kept in a local file
(`~/Library/Application Support/dev.mthan.tmp`), and *Clear* wipes them.

<br clear="right" />

&nbsp;

## Install

Download `tmp-<version>.dmg` from the latest [release](https://github.com/0xmthan/tmp/releases/latest),
open it and drag tmp into Applications. It needs macOS 14 or later on Apple
silicon.

tmp isn't notarized by Apple, so macOS blocks the first launch: open System
Settings › Privacy & Security, scroll down and click **Open Anyway**.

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

The **Files | Port** switch picks what's shared:

- **Files**: the shared list. The top level lists every item. With *Serve
  index.html instead of a listing* (Settings), folders with an `index.html`
  show it, and a single shared folder becomes the whole site at `/`, so static
  sites with absolute links work.
- **Port**: everything is forwarded to whatever runs on `localhost:<port>`.
  It sees `Host: localhost:<port>` (dev servers like Vite reject unknown hosts);
  the public host is in `X-Forwarded-Host`.

Dotfiles inside shared folders stay hidden, and symlinks never lead out of a
shared folder.

## Development

```
make run      # build build/tmp.app (bundling your Homebrew cloudflared) and open it
make app      # build only
make dmg      # build the installer DMG
make icon     # redraw AppIcon.icns after editing scripts/make-icon.swift
swift test    # server tests: real HTTP over spare ports, via curl
```

The app is signed ad hoc, so after each rebuild macOS may ask once whether tmp
can read its Keychain item: choose **Always Allow**. Install before turning on
**Launch at login**, so the login item points at `/Applications/tmp.app`
rather than a build folder.

`make dmg` builds the installer, `build/tmp-<version>.dmg` (needs
`brew install uv`).

To release: raise `CFBundleShortVersionString` in `Info.plist`, commit, then
tag and push (`git tag v0.2.0 && git push origin v0.2.0`). The release
workflow tests, builds the DMG and publishes it as a GitHub release. The app
checks the latest release at launch and once a day.

## License

MIT, see [LICENSE](LICENSE). tmp bundles
[cloudflared](https://github.com/cloudflare/cloudflared), which is Apache-2.0
([its license](licenses/cloudflared-LICENSE)).
