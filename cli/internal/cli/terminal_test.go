//go:build darwin || linux

package cli

import (
	"os"
	"os/exec"
	"strings"
	"sync"
	"syscall"
	"testing"
	"time"
	"unsafe"
)

const runsAsCLI = "KIKITORI_TEST_RUNS_AS_CLI"

// The tests start this binary again as the CLI, for a process that a real Ctrl-C can end.
func TestMain(m *testing.M) {
	if os.Getenv(runsAsCLI) != "" {
		os.Exit(Run(os.Args[1:], Env{Version: "test"}))
	}
	os.Exit(m.Run())
}

// typist runs the CLI on a terminal and types into it.
type typist struct {
	t        *testing.T
	command  *exec.Cmd
	master   *os.File
	terminal *os.File

	mu   sync.Mutex
	text string
	seen int
}

func (r *keyRig) typing(t *testing.T, args ...string) *typist {
	t.Helper()
	master, terminal, err := openPTY()
	if err != nil {
		t.Fatalf("no terminal: %v", err)
	}
	command := exec.Command(os.Args[0], args...)
	command.Env = []string{runsAsCLI + "=1"}
	for name, value := range r.vars() {
		command.Env = append(command.Env, name+"="+value)
	}
	command.Stdin, command.Stdout, command.Stderr = terminal, terminal, terminal
	command.SysProcAttr = &syscall.SysProcAttr{Setsid: true, Setctty: true}
	if err := command.Start(); err != nil {
		t.Fatal(err)
	}
	p := &typist{t: t, command: command, master: master, terminal: terminal}
	go func() {
		buffer := make([]byte, 4096)
		for {
			n, err := master.Read(buffer)
			p.mu.Lock()
			p.text += string(buffer[:n])
			p.mu.Unlock()
			if err != nil {
				return
			}
		}
	}()
	t.Cleanup(func() { _ = command.Process.Kill(); _ = terminal.Close(); _ = master.Close() })
	return p
}

func (p *typist) shown() string {
	p.mu.Lock()
	defer p.mu.Unlock()
	return strings.ReplaceAll(p.text, "\r\n", "\n")
}

// sees waits for text after what was seen before.
func (p *typist) sees(text string) {
	p.t.Helper()
	for deadline := time.Now().Add(10 * time.Second); time.Now().Before(deadline); time.Sleep(5 * time.Millisecond) {
		shown := p.shown()
		if at := strings.Index(shown[p.seen:], text); at >= 0 {
			p.seen += at + len(text)
			return
		}
	}
	p.t.Fatalf("%q did not come:\n%s", text, p.shown())
}

func (p *typist) types(text string) {
	p.t.Helper()
	if _, err := p.master.WriteString(text); err != nil {
		p.t.Fatal(err)
	}
}

func (p *typist) ends() int {
	p.t.Helper()
	done := make(chan struct{})
	go func() { _ = p.command.Wait(); close(done) }()
	select {
	case <-done:
	case <-time.After(10 * time.Second):
		p.t.Fatalf("it did not end:\n%s", p.shown())
	}
	time.Sleep(50 * time.Millisecond)
	return p.command.ProcessState.ExitCode()
}

// echoes asks the test's end: the other one is gone with the process on macOS.
func (p *typist) echoes() bool {
	var state syscall.Termios
	_, _, errno := syscall.Syscall(syscall.SYS_IOCTL, p.master.Fd(), getTermios, uintptr(unsafe.Pointer(&state)))
	return errno == 0 && state.Lflag&syscall.ECHO != 0 && state.Lflag&syscall.ICANON != 0
}

const (
	asksID       = "Access Key ID (hidden): "
	asksSecret   = "Secret Access Key (hidden): "
	asksEndpoint = "S3 Endpoint URL (at the bottom of the same page): "
	asksBucket   = "Bucket: "
)

func TestLoginOnATerminal(t *testing.T) {
	r := newKeyRig(t)
	p := r.typing(t, "auth", "login")
	p.sees("select Manage next to API Tokens.\n     https://dash.cloudflare.com/?to=/:account/r2/overview\n")
	p.sees("Select Create User API token.")
	p.sees("Object Read only")
	p.sees("Do not use the Token value.")
	p.sees(asksID)
	p.types(readKey + "\n")
	p.sees(asksSecret)
	p.types(goodSecret + "\n")
	p.sees(asksEndpoint)
	p.types(r.url + "\n")
	p.sees(asksBucket)
	p.types("meetings\n")
	p.sees("Bucket: meetings\nStatus: connected\n")
	if code := p.ends(); code != 0 || r.saved() != r.text("default", "meetings", readKey, goodSecret) {
		t.Fatalf("exit %d:\n%s", code, p.shown())
	}
	if strings.Contains(p.shown(), goodSecret) || strings.Contains(p.shown(), readKey) || !p.echoes() {
		t.Fatalf("a key is shown, or the terminal is left as it was for it:\n%s", p.shown())
	}
	t.Logf("\n%s", strings.NewReplacer(r.url, "http://127.0.0.1:PORT", r.home, "~/.config").Replace(p.shown()))
}

func TestATerminalIsAskedAgainForOnlyTheWrongValue(t *testing.T) {
	r := newKeyRig(t)
	p := r.typing(t, "auth", "login")
	for _, wrong := range [][2]string{
		{tokenValue + "\n", "That is the Token value. Paste the Access Key ID."},
		{goodSecret + "\n", "That is the Secret Access Key. Paste the Access Key ID."},
		{"0a0a 0a0a\n", "in the middle of the Access Key ID"},
		{"0a0a\n0a0a\n", "in the middle of the Access Key ID"},
		{"\n", "The Access Key ID is empty."},
	} {
		p.sees(asksID)
		p.types(wrong[0])
		p.sees(wrong[1])
	}
	p.sees(asksID)
	p.types("\n  " + readKey + " \n\n")
	for _, wrong := range [][2]string{
		{tokenValue + "\n", "That is the Token value. Paste the Secret Access Key."},
		{readKey + "\n", "That is the Access Key ID. Paste the Secret Access Key."},
		// The end of the paste has no line end, and must not come up in the next question.
		{goodSecret[:20] + "\ntail-of-the-secret", "in the middle of the Secret Access Key"},
	} {
		p.sees(asksSecret)
		p.types(wrong[0])
		p.sees(wrong[1])
	}
	p.sees(asksSecret)
	p.types(" " + goodSecret + "\n")
	for _, wrong := range []string{"meetings\n", "https://dash.cloudflare.com/\n", "https://account.r2.cloud\nflarestorage.com\n"} {
		p.sees(asksEndpoint)
		p.types(wrong)
		p.sees("That is not an S3 Endpoint URL.")
	}
	if len(r.sent()) != 0 {
		t.Fatalf("sent %v", r.sent())
	}
	p.sees(asksEndpoint)
	p.types(r.url + "/meetings\n")
	p.sees("Status: connected")
	if code := p.ends(); code != 0 || r.saved() != r.text("default", "meetings", readKey, goodSecret) {
		t.Fatalf("exit %d:\n%s", code, p.shown())
	}
	hasNoSecret(t, p.shown())
	for _, part := range []string{goodSecret[:20], "tail-of-the-secret", "0a0a 0a0a"} {
		if strings.Contains(p.shown(), part) {
			t.Fatalf("a part of a key is shown:\n%s", p.shown())
		}
	}
	t.Logf("\n%s", strings.NewReplacer(r.url, "http://127.0.0.1:PORT", r.home, "~/.config").Replace(p.shown()))
}

func TestKeysOnATerminal(t *testing.T) {
	r := newKeyRig(t)
	for _, c := range refusals() {
		t.Run(c.name, func(t *testing.T) {
			r.t = t
			r.set(c)
			before := r.text("default", "meetings", readKey, goodSecret)
			r.save(before)
			p := r.typing(t, "auth", "login")
			p.sees("Replace it? [y/N]: ")
			p.types("y\n")
			for _, answer := range [][2]string{{asksID, c.id}, {asksSecret, c.secret}, {asksEndpoint, r.url + "/" + c.bucket}} {
				p.sees(answer[0])
				p.types(answer[1] + "\n")
			}
			code := p.ends()
			if c.want == "" {
				if code != 0 || r.saved() != r.text("default", c.bucket, c.id, c.secret) {
					t.Fatalf("exit %d:\n%s", code, p.shown())
				}
			} else if code != 1 || r.saved() != before || !strings.Contains(p.shown(), "nothing was saved: "+c.want+"\n") {
				t.Fatalf("exit %d:\n%s", code, p.shown())
			}
			r.onlyRead()
		})
	}
}

func TestCtrlCSavesNothingAndLeavesTheTerminalAsItWas(t *testing.T) {
	r := newKeyRig(t)
	answers := [][2]string{{asksID, readKey}, {asksSecret, goodSecret}, {asksEndpoint, r.url}, {asksBucket, "meetings"}}
	for i, last := range answers {
		t.Run(last[0], func(t *testing.T) {
			before := r.text("other", "meetings", readKey, goodSecret)
			r.save(before)
			p := r.typing(t, "auth", "login")
			for _, answer := range answers[:i] {
				p.sees(answer[0])
				p.types(answer[1] + "\n")
			}
			p.sees(last[0])
			p.types(last[1][:4] + "\x03")
			if code := p.ends(); code == 0 || r.saved() != before || len(r.sent()) != 0 || !p.echoes() {
				t.Fatalf("exit %d, echo %v, sent %v:\n%s", code, p.echoes(), r.sent(), p.shown())
			}
		})
	}
}

func TestNoStepsWhenNothingIsAsked(t *testing.T) {
	r := newKeyRig(t)
	p := r.typing(t, "auth", "login", "--endpoint", r.url+"/meetings", "--access-key-id", readKey, "--secret-access-key", goodSecret)
	if code := p.ends(); code != 0 || strings.Contains(p.shown(), "Connect a bucket") {
		t.Fatalf("exit %d:\n%s", code, p.shown())
	}
}
