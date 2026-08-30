// Command tmp exposes something local at tmp.mthan.dev through a Cloudflare
// tunnel.
//
// The Cloudflare dashboard pins a tunnel's Service URL, so this always listens
// on that one fixed port and decides locally what sits behind it: a directory,
// a single file, or a reverse proxy to whatever port your app really uses.
// Changing what you expose never means touching the dashboard again.
package main

import (
	"bufio"
	"context"
	"errors"
	"fmt"
	"net"
	"net/http"
	"net/http/httputil"
	"net/url"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"time"
)

// defaultListen must match the Service URL configured on the tunnel
// (http://localhost:28080). Everything else is routed behind it locally.
//
// Deliberately not 8080: that collides with half the dev servers on a machine,
// and this port is pinned in the Cloudflare dashboard, so a collision means
// editing the route. It also stays below macOS's ephemeral range (49152+), so
// the kernel never hands it out to an outbound connection.
const defaultListen = 28080

const usage = `tmp — expose something local at tmp.mthan.dev through a Cloudflare tunnel.

  tmp serve                serve ./www/ as a browsable file listing
  tmp serve ~/Downloads    serve any other directory
  tmp serve report.pdf     serve a single file (siblings stay private)
  tmp 3000                 reverse-proxy whatever already runs on localhost:3000
  tmp serve --quick        throwaway *.trycloudflare.com URL, no token needed

Flags
  -q, --quick     use a quick tunnel instead of the named one
  -a, --all       include dotfiles in listings (serve mode)
      --index     serve index.html instead of a listing when present (serve mode)
      --listen N  port to listen on (default 28080; must match the tunnel's
                  Service URL in the Cloudflare dashboard)
  -h, --help      show this
`

type options struct {
	serve   bool
	path    string
	target  int // reverse-proxy target port, 0 when serving files
	listen  int
	quick   bool
	showAll bool
	index   bool
}

func main() {
	if err := run(); err != nil {
		fmt.Fprintf(os.Stderr, "\033[31merror\033[0m %v\n", err)
		os.Exit(1)
	}
}

func run() error {
	opts, err := parseArgs(os.Args[1:])
	if err != nil {
		return err
	}
	if opts == nil {
		return nil // --help
	}

	if _, err := exec.LookPath("cloudflared"); err != nil {
		return errors.New("cloudflared not installed. Run: brew install cloudflared")
	}

	handler, origin, err := buildHandler(opts)
	if err != nil {
		return err
	}

	// Signals first, so a ctrl-c during startup still tears everything down.
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()

	addr := fmt.Sprintf("127.0.0.1:%d", opts.listen)
	ln, err := net.Listen("tcp", addr)
	if err != nil {
		return fmt.Errorf("cannot listen on %s: %w", addr, err)
	}
	srv := &http.Server{Handler: logRequests(handler), ReadHeaderTimeout: 10 * time.Second}
	serverErr := make(chan error, 1)
	go func() {
		if err := srv.Serve(ln); err != nil && !errors.Is(err, http.ErrServerClosed) {
			serverErr <- err
		}
	}()
	info("%s on http://%s", origin, addr)

	tunnelArgs, hostname, err := tunnelCommand(opts)
	if err != nil {
		return err
	}

	cf := exec.Command("cloudflared", tunnelArgs...)
	cf.Stdout, cf.Stderr = os.Stdout, os.Stderr
	if err := cf.Start(); err != nil {
		return fmt.Errorf("starting cloudflared: %w", err)
	}
	if opts.quick {
		info("quick tunnel starting; watch for the *.trycloudflare.com URL below")
	} else {
		info("https://%s  ->  http://%s", hostname, addr)
	}
	info("ctrl-c to stop")

	cfDone := make(chan error, 1)
	go func() { cfDone <- cf.Wait() }()

	var runErr error
	select {
	case <-ctx.Done():
	case err := <-serverErr:
		runErr = fmt.Errorf("http server: %w", err)
	case err := <-cfDone:
		cf.Process = nil // already reaped
		if err != nil {
			runErr = fmt.Errorf("cloudflared exited: %w", err)
		} else {
			runErr = errors.New("cloudflared exited")
		}
	}

	// Stop cloudflared first so it drains before the origin disappears.
	if cf.Process != nil {
		_ = cf.Process.Signal(syscall.SIGTERM)
		select {
		case <-cfDone:
		case <-time.After(5 * time.Second):
			_ = cf.Process.Kill()
		}
	}
	shutdownCtx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	_ = srv.Shutdown(shutdownCtx)
	return runErr
}

func parseArgs(args []string) (*options, error) {
	opts := &options{listen: defaultListen}
	var positional []string

	for i := 0; i < len(args); i++ {
		arg := args[i]
		switch arg {
		case "-h", "--help":
			fmt.Print(usage)
			return nil, nil
		case "-q", "--quick":
			opts.quick = true
		case "-a", "--all":
			opts.showAll = true
		case "--index":
			opts.index = true
		case "--listen":
			if i+1 >= len(args) {
				return nil, errors.New("--listen needs a port")
			}
			i++
			n, err := strconv.Atoi(args[i])
			if err != nil || n < 1 || n > 65535 {
				return nil, fmt.Errorf("invalid --listen port: %s", args[i])
			}
			opts.listen = n
		case "serve":
			opts.serve = true
		default:
			if strings.HasPrefix(arg, "-") {
				return nil, fmt.Errorf("unknown flag: %s", arg)
			}
			positional = append(positional, arg)
		}
	}

	for _, arg := range positional {
		if n, err := strconv.Atoi(arg); err == nil {
			if n < 1 || n > 65535 {
				return nil, fmt.Errorf("port out of range: %d", n)
			}
			if opts.serve {
				return nil, fmt.Errorf("serve takes a path, not a port (use --listen %d to move the listener)", n)
			}
			opts.target = n
			continue
		}
		if !opts.serve {
			return nil, fmt.Errorf("unknown argument: %s (did you mean: tmp serve %s)", arg, arg)
		}
		if opts.path != "" {
			return nil, fmt.Errorf("serve takes one path, got both %q and %q", opts.path, arg)
		}
		opts.path = arg
	}

	if !opts.serve && opts.target == 0 {
		return nil, errors.New("nothing to expose. Try: tmp serve   (or: tmp 3000)")
	}
	if opts.serve && opts.target == opts.listen {
		return nil, errors.New("cannot proxy to the port we listen on")
	}
	return opts, nil
}

// buildHandler returns the handler plus a human description of what it exposes.
func buildHandler(opts *options) (http.Handler, string, error) {
	if !opts.serve {
		if opts.target == opts.listen {
			return nil, "", errors.New("cannot proxy to the port we listen on")
		}
		target, _ := url.Parse(fmt.Sprintf("http://127.0.0.1:%d", opts.target))
		proxy := httputil.NewSingleHostReverseProxy(target)
		proxy.ErrorHandler = func(w http.ResponseWriter, r *http.Request, err error) {
			http.Error(w, fmt.Sprintf("nothing reachable on localhost:%d", opts.target), http.StatusBadGateway)
		}
		if !listening(opts.target) {
			warn("nothing is listening on localhost:%d yet (requests will 502 until there is)", opts.target)
		}
		return proxy, fmt.Sprintf("proxying localhost:%d", opts.target), nil
	}

	path := opts.path
	if path == "" {
		// The default lives next to the binary, so `tmp serve` works anywhere.
		exe, err := os.Executable()
		if err != nil {
			return nil, "", err
		}
		path = filepath.Join(filepath.Dir(exe), "www")
		if err := os.MkdirAll(path, 0o755); err != nil {
			return nil, "", err
		}
	}
	fs, real, err := newFileServer(path, opts.showAll, opts.index)
	if err != nil {
		return nil, "", err
	}
	kind := "serving"
	if fs.single != "" {
		kind = "serving file"
	}
	return fs, fmt.Sprintf("%s %s", kind, real), nil
}

func tunnelCommand(opts *options) ([]string, string, error) {
	if opts.quick {
		return []string{"tunnel", "--no-autoupdate", "--url",
			fmt.Sprintf("http://localhost:%d", opts.listen)}, "", nil
	}
	env, err := loadEnv(".env")
	if err != nil {
		return nil, "", err
	}
	token := env["TUNNEL_TOKEN"]
	if token == "" {
		return nil, "", errors.New("TUNNEL_TOKEN is empty in .env")
	}
	hostname := env["TUNNEL_HOSTNAME"]
	if hostname == "" {
		hostname = "tmp.mthan.dev"
	}
	return []string{"tunnel", "--no-autoupdate", "run", "--token", token}, hostname, nil
}

// loadEnv reads a minimal KEY=VALUE file, tolerating comments, blank lines,
// `export` prefixes and quoted values.
func loadEnv(name string) (map[string]string, error) {
	f, err := os.Open(name)
	if err != nil {
		if os.IsNotExist(err) {
			return nil, errors.New(".env not found. Copy .env.example to .env and add your tunnel token")
		}
		return nil, err
	}
	defer f.Close()

	env := map[string]string{}
	sc := bufio.NewScanner(f)
	for sc.Scan() {
		line := strings.TrimSpace(sc.Text())
		if line == "" || strings.HasPrefix(line, "#") {
			continue
		}
		line = strings.TrimPrefix(line, "export ")
		key, val, ok := strings.Cut(line, "=")
		if !ok {
			continue
		}
		val = strings.TrimSpace(val)
		if len(val) >= 2 && (val[0] == '"' || val[0] == '\'') && val[len(val)-1] == val[0] {
			val = val[1 : len(val)-1]
		}
		env[strings.TrimSpace(key)] = val
	}
	return env, sc.Err()
}

func listening(port int) bool {
	c, err := net.DialTimeout("tcp", fmt.Sprintf("127.0.0.1:%d", port), 300*time.Millisecond)
	if err != nil {
		return false
	}
	_ = c.Close()
	return true
}

func info(format string, a ...any) {
	fmt.Fprintf(os.Stderr, "\033[36m•\033[0m %s\n", fmt.Sprintf(format, a...))
}

func warn(format string, a ...any) {
	fmt.Fprintf(os.Stderr, "\033[33mwarn\033[0m  %s\n", fmt.Sprintf(format, a...))
}
