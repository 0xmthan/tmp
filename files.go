package main

import (
	"fmt"
	"html/template"
	"log"
	"mime"
	"net/http"
	"net/url"
	"os"
	"path"
	"path/filepath"
	"sort"
	"strings"
	"time"
)

// newFileServer serves either a directory (browsable listing) or a single file.
//
// It is built to sit behind a public tunnel, so it hides dotfiles and refuses
// to follow symlinks out of the served root unless told otherwise.
func newFileServer(target string, showAll, useIndex bool) (*fileServer, string, error) {
	abs, err := filepath.Abs(target)
	if err != nil {
		return nil, "", fmt.Errorf("resolving %s: %w", target, err)
	}
	// Resolve once so per-request containment checks compare like with like.
	real, err := filepath.EvalSymlinks(abs)
	if err != nil {
		return nil, "", fmt.Errorf("cannot serve %s: %w", abs, err)
	}
	fi, err := os.Stat(real)
	if err != nil {
		return nil, "", fmt.Errorf("cannot serve %s: %w", abs, err)
	}

	s := &fileServer{showAll: showAll, useIndex: useIndex}
	if fi.IsDir() {
		s.root = real
	} else {
		// A single file is served from its own directory, but only that one
		// entry is reachable — the siblings stay private.
		s.root = filepath.Dir(real)
		s.single = real
	}
	return s, real, nil
}

type fileServer struct {
	root     string // directory that bounds every request
	single   string // when set, the only file this server will hand out
	showAll  bool
	useIndex bool
}

func (s *fileServer) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet && r.Method != http.MethodHead {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}

	urlPath := path.Clean("/" + strings.TrimPrefix(r.URL.Path, "/"))

	// Single-file mode: the file answers at / and at its own name, nothing else.
	if s.single != "" {
		if urlPath == "/" || urlPath == "/"+filepath.Base(s.single) {
			serveFile(w, r, s.single)
			return
		}
		http.NotFound(w, r)
		return
	}

	target := filepath.Join(s.root, filepath.FromSlash(urlPath))

	// EvalSymlinks collapses any link chain; the prefix test then rejects
	// anything that resolved outside the root (traversal or escaping symlink).
	real, err := filepath.EvalSymlinks(target)
	if err != nil {
		http.NotFound(w, r)
		return
	}
	if !s.within(real) {
		http.Error(w, "forbidden", http.StatusForbidden)
		return
	}

	info, err := os.Stat(real)
	if err != nil {
		http.NotFound(w, r)
		return
	}

	if !info.IsDir() {
		if !s.showAll && isHidden(filepath.Base(real)) {
			http.NotFound(w, r)
			return
		}
		serveFile(w, r, real)
		return
	}

	// Directories need a trailing slash so relative links resolve correctly.
	if !strings.HasSuffix(r.URL.Path, "/") {
		http.Redirect(w, r, r.URL.Path+"/", http.StatusMovedPermanently)
		return
	}

	if s.useIndex {
		if idx := filepath.Join(real, "index.html"); fileExists(idx) {
			http.ServeFile(w, r, idx)
			return
		}
	}

	s.listing(w, r, real, urlPath)
}

func (s *fileServer) listing(w http.ResponseWriter, r *http.Request, dir, urlPath string) {
	entries, err := os.ReadDir(dir)
	if err != nil {
		http.Error(w, "cannot read directory", http.StatusInternalServerError)
		return
	}

	items := make([]item, 0, len(entries))
	for _, e := range entries {
		if !s.showAll && isHidden(e.Name()) {
			continue
		}
		// A symlink pointing outside the root would 403 on click; don't list it.
		if e.Type()&os.ModeSymlink != 0 && !s.contains(filepath.Join(dir, e.Name())) {
			continue
		}
		info, err := e.Info()
		if err != nil {
			continue
		}
		it := item{
			Name:  e.Name(),
			Href:  url.PathEscape(e.Name()),
			IsDir: e.IsDir(),
			Mod:   info.ModTime().Format("2006-01-02 15:04"),
		}
		if e.IsDir() {
			it.Name += "/"
			it.Href += "/"
			it.Size = "—"
		} else {
			it.Size = humanSize(info.Size())
		}
		items = append(items, it)
	}

	// Directories first, then case-insensitive by name.
	sort.Slice(items, func(a, b int) bool {
		if items[a].IsDir != items[b].IsDir {
			return items[a].IsDir
		}
		return strings.ToLower(items[a].Name) < strings.ToLower(items[b].Name)
	})

	data := page{
		Path:   urlPath,
		Items:  items,
		Parent: urlPath != "/",
		Empty:  len(items) == 0,
	}
	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	if err := tmpl.Execute(w, data); err != nil {
		log.Printf("render %s: %v", urlPath, err)
	}
}

// serveFile hands out a file, except that a browser opening an audio or video
// file directly gets a small player page instead. Not every browser will play
// every format as a page of its own (Firefox, and so Zen, downloads WAV), but
// they all play it in an <audio> element, which fetches this same URL with
// Sec-Fetch-Dest: audio and so gets the raw bytes.
func serveFile(w http.ResponseWriter, r *http.Request, name string) {
	kind, _, _ := strings.Cut(mime.TypeByExtension(filepath.Ext(name)), "/")
	if kind == "audio" || kind == "video" {
		// One URL, two bodies: keep shared caches (Cloudflare) out of it and
		// tell the browser's own cache what the choice depends on.
		w.Header().Set("Cache-Control", "private")
		w.Header().Add("Vary", "Sec-Fetch-Dest")
		if r.Header.Get("Sec-Fetch-Dest") == "document" {
			data := player{
				Name:  filepath.Base(name),
				Src:   "./" + url.PathEscape(filepath.Base(name)),
				Video: kind == "video",
			}
			w.Header().Set("Content-Type", "text/html; charset=utf-8")
			if err := playerTmpl.Execute(w, data); err != nil {
				log.Printf("render player %s: %v", name, err)
			}
			return
		}
	}
	http.ServeFile(w, r, name)
}

type player struct {
	Name  string
	Src   string
	Video bool
}

type item struct {
	Name  string
	Href  string
	Size  string
	Mod   string
	IsDir bool
}

type page struct {
	Path   string
	Items  []item
	Parent bool
	Empty  bool
}

// within reports whether an already-resolved path sits inside the served root.
func (s *fileServer) within(real string) bool {
	return real == s.root || strings.HasPrefix(real, s.root+string(os.PathSeparator))
}

// contains resolves p and reports whether it stays inside the served root.
func (s *fileServer) contains(p string) bool {
	real, err := filepath.EvalSymlinks(p)
	return err == nil && s.within(real)
}

func isHidden(name string) bool { return strings.HasPrefix(name, ".") }

func fileExists(p string) bool {
	fi, err := os.Stat(p)
	return err == nil && !fi.IsDir()
}

func humanSize(n int64) string {
	const unit = 1024
	if n < unit {
		return fmt.Sprintf("%d B", n)
	}
	div, exp := int64(unit), 0
	for n/div >= unit && exp < 3 {
		div *= unit
		exp++
	}
	return fmt.Sprintf("%.1f %cB", float64(n)/float64(div), "KMGT"[exp])
}

func logRequests(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		start := time.Now()
		next.ServeHTTP(w, r)
		log.Printf("%s %s (%s)", r.Method, r.URL.Path, time.Since(start).Round(time.Millisecond))
	})
}

var tmpl = template.Must(template.New("listing").Parse(`<!doctype html>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>{{.Path}}</title>
<style>
  :root { color-scheme: light dark; --fg:#1a1a1a; --dim:#6b7280; --bg:#fbfbfa; --line:#e6e4e0; --accent:#2563eb; }
  @media (prefers-color-scheme: dark) {
    :root { --fg:#e8e6e3; --dim:#9ca3af; --bg:#1c1c1a; --line:#333230; --accent:#7aa2f7; }
  }
  body { margin:0; padding:2.5rem 1.5rem; background:var(--bg); color:var(--fg);
         font:14px/1.6 ui-monospace, SFMono-Regular, Menlo, monospace; }
  main { max-width:52rem; margin:0 auto; }
  h1 { font-size:1rem; font-weight:600; margin:0 0 1.25rem; word-break:break-all; }
  table { width:100%; border-collapse:collapse; }
  th { text-align:left; font-weight:500; color:var(--dim); font-size:.75rem;
       text-transform:uppercase; letter-spacing:.05em; padding:0 .75rem .5rem 0;
       border-bottom:1px solid var(--line); }
  td { padding:.4rem .75rem .4rem 0; border-bottom:1px solid var(--line); vertical-align:top; }
  td.n { width:100%; word-break:break-all; }
  td.s, td.m { white-space:nowrap; color:var(--dim); text-align:right; }
  a { color:var(--accent); text-decoration:none; }
  a:hover { text-decoration:underline; }
  .empty { color:var(--dim); padding:2rem 0; }
</style>
<main>
  <h1>{{.Path}}</h1>
  {{if .Empty}}
    <p class="empty">This directory is empty.{{if .Parent}} <a href="../">Go up</a>{{end}}</p>
  {{else}}
    <table>
      <thead><tr><th>Name</th><th style="text-align:right">Size</th><th style="text-align:right">Modified</th></tr></thead>
      <tbody>
        {{if .Parent}}<tr><td class="n"><a href="../">../</a></td><td class="s">—</td><td class="m"></td></tr>{{end}}
        {{range .Items}}
        <tr>
          <td class="n"><a href="{{.Href}}">{{.Name}}</a></td>
          <td class="s">{{.Size}}</td>
          <td class="m">{{.Mod}}</td>
        </tr>
        {{end}}
      </tbody>
    </table>
  {{end}}
</main>
`))

var playerTmpl = template.Must(template.New("player").Parse(`<!doctype html>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>{{.Name}}</title>
<style>
  :root { color-scheme: light dark; --fg:#1a1a1a; --bg:#fbfbfa; }
  @media (prefers-color-scheme: dark) {
    :root { --fg:#e8e6e3; --bg:#1c1c1a; }
  }
  body { margin:0; min-height:100vh; display:grid; place-items:center; background:var(--bg); color:var(--fg);
         font:14px/1.6 ui-monospace, SFMono-Regular, Menlo, monospace; }
  main { display:grid; justify-items:center; gap:1.25rem; padding:1.5rem; width:100%; box-sizing:border-box; }
  h1 { font-size:1rem; font-weight:600; margin:0; word-break:break-all; text-align:center; }
  audio { width:min(32rem, 100%); }
  video { max-width:100%; max-height:80vh; }
</style>
<main>
  <h1>{{.Name}}</h1>
  {{if .Video}}<video controls autoplay src="{{.Src}}"></video>{{else}}<audio controls autoplay src="{{.Src}}"></audio>{{end}}
</main>
`))
