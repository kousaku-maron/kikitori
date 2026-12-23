package cli

import (
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/kousaku-maron/kikitori/cli/internal/r2"
)

// Keys in the form of real ones. Written out, they would look like leaked keys.
var (
	readKey    = strings.Repeat("0a", 16)
	writeKey   = strings.Repeat("0b", 16)
	noKey      = strings.Repeat("0c", 16)
	otherKey   = strings.Repeat("0d", 16)
	unknownKey = strings.Repeat("0e", 16)
	goodSecret = strings.Repeat("1a", 32)
	badSecret  = strings.Repeat("1b", 32)
	tokenValue = "cfut_" + strings.Repeat("x", 48)
)

// keyRig is an R2 with the bucket "meetings" that checks signatures and the time, as the real one does.
type keyRig struct {
	t    *testing.T
	url  string
	home string

	mu       sync.Mutex
	requests []string
	clock    time.Duration // of the server, from now
	isCut    bool
}

func newKeyRig(t *testing.T) *keyRig {
	rig := &keyRig{t: t, home: t.TempDir()}
	may := map[string]string{readKey: "GET", writeKey: "GET PUT DELETE", noKey: "", otherKey: ""}
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		rig.mu.Lock()
		rig.requests = append(rig.requests, r.Method+" "+r.URL.Path)
		clock, isCut := rig.clock, rig.isCut
		rig.mu.Unlock()
		if isCut {
			panic(http.ErrAbortHandler)
		}
		refuse := func(status int, code string) {
			w.WriteHeader(status)
			_, _ = fmt.Fprintf(w, "<Error><Code>%s</Code><Message>private words</Message></Error>", code)
		}
		sent, err := time.Parse("20060102T150405Z", r.Header.Get("x-amz-date"))
		if off := time.Now().Add(clock).Sub(sent); err != nil || off > 15*time.Minute || off < -15*time.Minute {
			refuse(http.StatusForbidden, "RequestTimeTooSkewed")
			return
		}
		_, credential, _ := strings.Cut(r.Header.Get("Authorization"), "Credential=")
		id, _, _ := strings.Cut(credential, "/")
		methods, known := may[id]
		if !known {
			refuse(http.StatusUnauthorized, "Unauthorized")
			return
		}
		u, _ := url.Parse("http://" + r.Host + r.URL.String())
		again := &http.Request{Method: r.Method, URL: u, Header: http.Header{}}
		r2.NewSigner(id, goodSecret).Sign(again, nil, sent)
		if again.Header.Get("Authorization") != r.Header.Get("Authorization") {
			refuse(http.StatusForbidden, "SignatureDoesNotMatch")
			return
		}
		bucket, object, _ := strings.Cut(strings.TrimPrefix(r.URL.Path, "/"), "/")
		if bucket != "meetings" || !strings.Contains(methods, r.Method) {
			refuse(http.StatusForbidden, "AccessDenied")
			return
		}
		switch object {
		case "":
			_, _ = fmt.Fprint(w, `<ListBucketResult><IsTruncated>false</IsTruncated></ListBucketResult>`)
		case r2.IndexKey:
			_ = json.NewEncoder(w).Encode(r2.Index{Version: 1, Meetings: []r2.MeetingSummary{}})
		default:
			w.WriteHeader(http.StatusNotFound)
		}
	}))
	srv.Config.ErrorLog = nil
	t.Cleanup(srv.Close)
	rig.url = srv.URL
	return rig
}

func (r *keyRig) vars() map[string]string {
	return map[string]string{"XDG_CONFIG_HOME": r.home, "HOME": filepath.Join(r.home, "no-home")}
}

func (r *keyRig) path() string { return filepath.Join(r.home, "kikitori", "credentials") }

func (r *keyRig) save(text string) {
	r.t.Helper()
	if err := os.MkdirAll(filepath.Dir(r.path()), 0o700); err != nil {
		r.t.Fatal(err)
	}
	if err := os.WriteFile(r.path(), []byte(text), 0o600); err != nil {
		r.t.Fatal(err)
	}
}

func (r *keyRig) saved() string {
	data, _ := os.ReadFile(r.path())
	return string(data)
}

func (r *keyRig) sent() []string {
	r.mu.Lock()
	defer r.mu.Unlock()
	return append([]string{}, r.requests...)
}

func (r *keyRig) text(name, bucket, id, secret string) string {
	return fmt.Sprintf("[%s]\nendpoint = %s/%s\naccess_key_id = %s\nsecret_access_key = %s\n", name, r.url, bucket, id, secret)
}

type refusal struct {
	name               string
	bucket, id, secret string
	clock              time.Duration
	isCut              bool
	want               string // empty when the key is right
}

func refusals() []refusal {
	cannotRead := func(bucket string) string {
		return `this key cannot read the bucket "` + bucket + `". Check the name of the bucket, and that the token has Object Read only (or Object Read & Write) for this bucket`
	}
	return []refusal{
		{name: "reads only", bucket: "meetings", id: readKey, secret: goodSecret},
		{name: "reads and writes", bucket: "meetings", id: writeKey, secret: goodSecret},
		{name: "no permission", bucket: "meetings", id: noKey, secret: goodSecret, want: cannotRead("meetings")},
		{name: "another bucket", bucket: "others", id: readKey, secret: goodSecret, want: cannotRead("others")},
		{name: "unknown or expired", bucket: "meetings", id: unknownKey, secret: goodSecret,
			want: "R2 does not accept this key. Check the Access Key ID, and that the token has not expired and is not deleted"},
		{name: "two keys that do not match", bucket: "meetings", id: readKey, secret: badSecret,
			want: "the Access Key ID and the Secret Access Key do not match. Paste both again, from the same token"},
		{name: "a wrong clock", bucket: "meetings", id: readKey, secret: goodSecret, clock: time.Hour,
			want: "the clock of this computer seems to be wrong. Set the date and the time, and try again"},
		{name: "a cut connection", bucket: "meetings", id: readKey, secret: goodSecret, isCut: true,
			want: "cannot reach R2: the connection was cut. Check the network and the S3 Endpoint URL"},
	}
}

func (r *keyRig) set(c refusal) {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.clock, r.isCut, r.requests = c.clock, c.isCut, nil
}

func (r *keyRig) onlyRead() {
	r.t.Helper()
	for _, request := range r.sent() {
		if !strings.HasPrefix(request, "GET ") {
			r.t.Fatalf("the CLI only reads, but sent %s", request)
		}
	}
}

func hasNoSecret(t *testing.T, texts ...string) {
	t.Helper()
	for _, text := range texts {
		for _, secret := range []string{goodSecret, badSecret, tokenValue, readKey, unknownKey, "private words"} {
			if strings.Contains(text, secret) {
				t.Fatalf("a secret is in:\n%s", text)
			}
		}
	}
}

// login, verify, and the commands that read say the same about the same key.
func TestEveryCommandSaysTheSameAboutAKey(t *testing.T) {
	r := newKeyRig(t)
	for _, c := range refusals() {
		t.Run(c.name, func(t *testing.T) {
			r.t = t
			r.set(c)
			before := r.text("other", "meetings", readKey, goodSecret)
			r.save(before)
			code, stdout, stderr := runCLINow(t, []string{"auth", "login", "--profile", "new"},
				strings.Join([]string{r.url + "/" + c.bucket, c.id, c.secret, ""}, "\n"), r.vars())
			hasNoSecret(t, stdout, stderr)
			if strings.Contains(stderr, "Connect a bucket") {
				t.Fatalf("the steps are only for a terminal: %s", stderr)
			}
			if c.want == "" {
				if code != 0 || r.saved() != before+"\n"+r.text("new", c.bucket, c.id, c.secret) || !strings.HasPrefix(stdout, "Bucket: meetings\nStatus: connected\n") {
					t.Fatalf("exit %d: %s%s\n%s", code, stdout, stderr, r.saved())
				}
			} else if code != 1 || r.saved() != before || !strings.HasSuffix(stderr, "nothing was saved: "+c.want+"\n") {
				t.Fatalf("exit %d: %s", code, stderr)
			}

			r.save(r.text("default", c.bucket, c.id, c.secret))
			for _, args := range [][]string{{"verify"}, {"list-meetings"}, {"list-meeting-folders"}, {"get-meetings", "a"},
				{"get-meeting-transcript", "a"}, {"search-meetings", "a"}, {"search-transcripts", "a"}} {
				code, stdout, stderr := runCLINow(t, args, "", r.vars())
				hasNoSecret(t, stdout, stderr)
				if c.want != "" && (code != 1 || stderr != "Error: "+c.want+"\n") {
					t.Fatalf("%v: exit %d: %s", args, code, stderr)
				}
			}
			r.onlyRead()
		})
	}
}

func TestAnUnknownAddressDoesNotShowTheAccount(t *testing.T) {
	r := newKeyRig(t)
	r.save("[default]\nendpoint = http://account-1.invalid/meetings\naccess_key_id = k\nsecret_access_key = s\n")
	code, _, stderr := runCLINow(t, []string{"verify"}, "", r.vars())
	if code != 1 || strings.Contains(stderr, "account-1") || !strings.HasPrefix(stderr, "Error: cannot reach R2: ") {
		t.Fatalf("exit %d: %s", code, stderr)
	}
}

// What scripts pipe is read in the order it always was, and a wrong value ends the command unsent.
func TestPipedValuesKeepTheirOrder(t *testing.T) {
	r := newKeyRig(t)
	for _, tc := range []struct {
		name  string
		input []string
		args  []string
		want  string
	}{
		{"with the bucket in the URL", []string{r.url + "/meetings", readKey, goodSecret}, nil, ""},
		{"with the bucket on its own", []string{r.url, "meetings", readKey, goodSecret}, nil, ""},
		{"with the URL as an option", []string{"meetings", readKey, goodSecret}, []string{"--endpoint", r.url}, ""},
		{"space around the values", []string{"  " + r.url + "/meetings ", "\t" + readKey + " ", goodSecret + "\r"}, nil, ""},
		{"the order of the terminal", []string{readKey, goodSecret, r.url + "/meetings"}, nil, "in this order: S3 Endpoint URL, Bucket"},
		{"the token value", []string{"https://account.r2.cloudflarestorage.com/meetings", tokenValue, goodSecret}, nil, "That is the Token value. Paste the Access Key ID."},
		{"the other way round", []string{"https://account.r2.cloudflarestorage.com/meetings", goodSecret, readKey}, nil, "That is the Secret Access Key. Paste the Access Key ID."},
		{"a space in the middle", []string{r.url + "/meetings", readKey, "a b"}, nil, "in the middle of the Secret Access Key"},
		{"an option", nil, []string{"--access-key-id", tokenValue}, "--access-key-id: That is the Token value."},
		{"a line break after --secret-stdin", []string{"a", "b"}, []string{"--secret-stdin", "--endpoint", r.url + "/meetings", "--access-key-id", readKey}, "in the middle of the Secret Access Key"},
		{"nothing", []string{""}, []string{"--endpoint", r.url + "/meetings"}, "The Access Key ID is empty."},
		{"too little", []string{r.url + "/meetings", readKey}, nil, "cannot read the Secret Access Key: the input ended too early"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			r.set(refusal{})
			_ = os.Remove(r.path())
			input := ""
			if len(tc.input) > 0 {
				input = strings.Join(tc.input, "\n") + "\n"
			}
			code, stdout, stderr := runCLINow(t, append([]string{"auth", "login"}, tc.args...), input, r.vars())
			hasNoSecret(t, stdout, stderr)
			if tc.want == "" {
				if code != 0 || r.saved() != r.text("default", "meetings", readKey, goodSecret) {
					t.Fatalf("exit %d: %s", code, stderr)
				}
				return
			}
			if code != 1 || !strings.Contains(stderr, tc.want) || r.saved() != "" || len(r.sent()) != 0 {
				t.Fatalf("exit %d, sent %v: %s", code, r.sent(), stderr)
			}
		})
	}
}

// runCLINow is runCLI with the clock of this computer, which the fake R2 checks.
func runCLINow(t *testing.T, args []string, stdin string, vars map[string]string) (code int, stdout, stderr string) {
	t.Helper()
	var out, errs strings.Builder
	code = Run(args, Env{Version: "test", Stdin: strings.NewReader(stdin), Stdout: &out, Stderr: &errs,
		Getenv: func(k string) string { return vars[k] }})
	return code, out.String(), errs.String()
}
