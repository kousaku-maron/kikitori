package cli

import (
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"

	"github.com/kousaku-maron/kikitori/cli/internal/r2"
)

// authRig is a home folder and a fake R2 with two buckets, each with its own key:
// "meetings" for ak-default-0001 and "work-meetings" for ak-work-00000002.
type authRig struct {
	t   *testing.T
	url string
	dir string // the kikitori folder in XDG_CONFIG_HOME
	env map[string]string
}

const (
	defaultKey    = "ak-default-0001"
	defaultSecret = "sk-default-secret"
	workKey       = "ak-work-00000002"
	workSecret    = "sk-work-secret"
)

func newAuthRig(t *testing.T) *authRig {
	t.Helper()
	buckets := map[string]struct{ key, title string }{
		"meetings":      {defaultKey, "Weekly sync"},
		"work-meetings": {workKey, "Budget review"},
	}
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		bucket, object, _ := strings.Cut(strings.TrimPrefix(r.URL.Path, "/"), "/")
		b, ok := buckets[bucket]
		if !ok || !strings.HasPrefix(r.Header.Get("Authorization"), "AWS4-HMAC-SHA256 Credential="+b.key+"/") {
			w.WriteHeader(http.StatusForbidden)
			return
		}
		switch object {
		case "":
			_, _ = fmt.Fprint(w, `<ListBucketResult><IsTruncated>false</IsTruncated></ListBucketResult>`)
		case r2.IndexKey:
			_ = json.NewEncoder(w).Encode(r2.Index{Version: 1, Meetings: []r2.MeetingSummary{
				{ID: "20261221-110000", State: "done", StartedAt: fixedNow, Title: strPtr(b.title)},
			}})
		default:
			w.WriteHeader(http.StatusNotFound)
		}
	}))
	t.Cleanup(srv.Close)
	xdg := t.TempDir()
	return &authRig{
		t: t, url: srv.URL, dir: filepath.Join(xdg, "kikitori"),
		env: map[string]string{"XDG_CONFIG_HOME": xdg, "HOME": filepath.Join(xdg, "no-home")},
	}
}

func (r *authRig) path(name string) string { return filepath.Join(r.dir, name) }

// run also checks what must hold for every command: no secret and no Japanese in the output.
func (r *authRig) run(stdin string, args ...string) (code int, stdout, stderr string) {
	r.t.Helper()
	code, stdout, stderr = runCLI(r.t, args, stdin, r.env)
	for _, secret := range []string{defaultSecret, workSecret, defaultKey, workKey, "sk-other"} {
		if strings.Contains(stdout+stderr, secret) {
			r.t.Fatalf("%v printed a key: out=%s err=%s", args, stdout, stderr)
		}
	}
	if japanese.MatchString(stdout + stderr) {
		r.t.Fatalf("%v printed Japanese: out=%s err=%s", args, stdout, stderr)
	}
	return code, stdout, stderr
}

func (r *authRig) ok(args ...string) string {
	r.t.Helper()
	code, stdout, stderr := r.run("", args...)
	if code != 0 {
		r.t.Fatalf("%v: exit %d: %s", args, code, stderr)
	}
	return stdout
}

// fails wants exit code 1 and every part in the error.
func (r *authRig) fails(parts []string, args ...string) {
	r.t.Helper()
	code, stdout, stderr := r.run("", args...)
	if code != 1 || stdout != "" {
		r.t.Fatalf("%v: exit %d: out=%s err=%s", args, code, stdout, stderr)
	}
	for _, part := range parts {
		if !strings.Contains(stderr, part) {
			r.t.Fatalf("%v: no %q in %s", args, part, stderr)
		}
	}
}

func (r *authRig) login(bucket, key, secret string, args ...string) (int, string, string) {
	r.t.Helper()
	return r.run(secret+"\n", append([]string{"auth", "login",
		"--endpoint", r.url + "/" + bucket, "--access-key-id", key, "--secret-stdin"}, args...)...)
}

func (r *authRig) mustLogin(bucket, key, secret string, args ...string) (stdout string) {
	r.t.Helper()
	code, stdout, stderr := r.login(bucket, key, secret, args...)
	if code != 0 {
		r.t.Fatalf("login %s: exit %d: %s", bucket, code, stderr)
	}
	return stdout
}

func (r *authRig) write(name, text string) {
	r.t.Helper()
	if err := os.MkdirAll(r.dir, 0o700); err != nil {
		r.t.Fatal(err)
	}
	if err := os.WriteFile(r.path(name), []byte(text), 0o600); err != nil {
		r.t.Fatal(err)
	}
}

func (r *authRig) read(path string) string {
	r.t.Helper()
	data, err := os.ReadFile(path)
	if err != nil {
		r.t.Fatal(err)
	}
	return string(data)
}

func exists(path string) bool {
	_, err := os.Lstat(path)
	return err == nil
}

func (r *authRig) profileText(name, bucket, key, secret string) string {
	return fmt.Sprintf("[%s]\nendpoint = %s/%s\naccess_key_id = %s\nsecret_access_key = %s\n", name, r.url, bucket, key, secret)
}

func (r *authRig) bothText() string {
	return r.profileText("default", "meetings", defaultKey, defaultSecret) + "\n" +
		r.profileText("work", "work-meetings", workKey, workSecret)
}

func (r *authRig) oldConfig() string {
	return fmt.Sprintf(`{"endpoint": %q, "bucket": "meetings", "access_key_id": %q, "secret_access_key": %q}`, r.url, defaultKey, defaultSecret)
}

func (r *authRig) titleFrom(args ...string) string {
	r.t.Helper()
	var items []r2.MeetingSummary
	if err := json.Unmarshal([]byte(r.ok(append([]string{"list-meetings", "--format", "json"}, args...)...)), &items); err != nil || len(items) != 1 {
		r.t.Fatalf("list-meetings: %v, %v", items, err)
	}
	return *items[0].Title
}

func TestProfilesReadTheirOwnBuckets(t *testing.T) {
	r := newAuthRig(t)
	r.mustLogin("meetings", defaultKey, defaultSecret)
	r.mustLogin("work-meetings", workKey, workSecret, "--profile", "work")

	if got := r.read(r.path("credentials")); got != r.bothText() {
		t.Fatalf("got:\n%s", got)
	}
	if runtime.GOOS != "windows" {
		for path, want := range map[string]os.FileMode{r.dir: 0o700, r.path("credentials"): 0o600} {
			if info, err := os.Stat(path); err != nil || info.Mode().Perm() != want {
				t.Fatalf("%s: %v, %v", path, info.Mode(), err)
			}
		}
	}
	for _, tc := range []struct {
		title string
		args  []string
	}{
		{"Weekly sync", nil},
		{"Weekly sync", []string{"--profile", "default"}},
		{"Budget review", []string{"--profile", "work"}},
	} {
		if got := r.titleFrom(tc.args...); got != tc.title {
			t.Fatalf("%v: got %s", tc.args, got)
		}
	}
	if got := r.ok("auth", "list"); got != "PROFILE   BUCKET          STATUS\ndefault   meetings        set up\nwork      work-meetings   set up\n" {
		t.Fatalf("got:\n%s", got)
	}
	var list []map[string]any
	if err := json.Unmarshal([]byte(r.ok("auth", "list", "--format", "json")), &list); err != nil || len(list) != 2 ||
		list[1]["profile"] != "work" || list[1]["bucket"] != "work-meetings" || list[1]["configured"] != true {
		t.Fatalf("got %v, %v", list, err)
	}
}

func TestWhichConnectionIsUsed(t *testing.T) {
	r := newAuthRig(t)
	r.write("credentials", r.bothText())
	envKeys := map[string]string{
		"KIKITORI_R2_ENDPOINT":          r.url + "/work-meetings",
		"KIKITORI_R2_ACCESS_KEY_ID":     workKey,
		"KIKITORI_R2_SECRET_ACCESS_KEY": workSecret,
	}
	for _, tc := range []struct {
		name            string
		env             []map[string]string
		args            []string
		bucket, profile string
		source          string
	}{
		{"nothing", nil, nil, "meetings", "default", "default"},
		{"KIKITORI_PROFILE", []map[string]string{{"KIKITORI_PROFILE": "work"}}, nil, "work-meetings", "work", "env_profile"},
		{"keys beat KIKITORI_PROFILE", []map[string]string{envKeys, {"KIKITORI_PROFILE": "default"}}, nil, "work-meetings", "", "env_credentials"},
		{"--profile beats both", []map[string]string{envKeys, {"KIKITORI_PROFILE": "work"}}, []string{"--profile", "default"}, "meetings", "default", "flag"},
		{"--profile beats some of the keys", []map[string]string{{"KIKITORI_R2_ACCESS_KEY_ID": "other"}}, []string{"--profile=work"}, "work-meetings", "work", "flag"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			r := &authRig{t: t, url: r.url, dir: r.dir, env: map[string]string{"XDG_CONFIG_HOME": filepath.Dir(r.dir)}}
			for _, vars := range tc.env {
				for k, v := range vars {
					r.env[k] = v
				}
			}
			for _, command := range [][]string{{"auth", "status"}, {"verify"}} {
				var got struct{ Bucket, Profile, ProfileSource string }
				out := r.ok(append(append(command, "--format", "json"), tc.args...)...)
				if err := json.Unmarshal([]byte(out), &got); err != nil {
					t.Fatal(err)
				}
				if got.Bucket != tc.bucket || got.Profile != tc.profile || got.ProfileSource != tc.source {
					t.Fatalf("%v: got %+v", command, got)
				}
			}
		})
	}
}

// Before, a variable replaced one value of the file. Now it is all of them or an error.
func TestSomeOfTheKeysInTheEnvironmentAreAnError(t *testing.T) {
	full := map[string]string{
		"KIKITORI_R2_ACCOUNT_ID": "acct-1", "KIKITORI_R2_BUCKET": "b",
		"KIKITORI_R2_ACCESS_KEY_ID": "ak", "KIKITORI_R2_SECRET_ACCESS_KEY": "sk",
	}
	for _, tc := range []struct {
		name    string
		set     map[string]string
		missing string
	}{
		{"only the endpoint", map[string]string{"KIKITORI_R2_ENDPOINT": "http://127.0.0.1:1/b"}, "Set KIKITORI_R2_ACCESS_KEY_ID, KIKITORI_R2_SECRET_ACCESS_KEY too"},
		{"only the bucket", map[string]string{"KIKITORI_R2_BUCKET": "b"}, "Set KIKITORI_R2_ENDPOINT, KIKITORI_R2_ACCESS_KEY_ID, KIKITORI_R2_SECRET_ACCESS_KEY too"},
		{"an endpoint without a bucket", map[string]string{"KIKITORI_R2_ENDPOINT": "http://127.0.0.1:1", "KIKITORI_R2_ACCESS_KEY_ID": "ak", "KIKITORI_R2_SECRET_ACCESS_KEY": "sk"}, "Set KIKITORI_R2_BUCKET too"},
		{"no secret", map[string]string{"KIKITORI_R2_ENDPOINT": "http://127.0.0.1:1/b", "KIKITORI_R2_ACCESS_KEY_ID": "ak"}, "Set KIKITORI_R2_SECRET_ACCESS_KEY too"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			r := newAuthRig(t)
			r.write("credentials", r.bothText())
			for k, v := range tc.set {
				r.env[k] = v
			}
			r.fails([]string{tc.missing, "--profile"}, "list-meetings")
			r.fails([]string{tc.missing}, "auth", "status")
		})
	}
	t.Run("the account ID and the bucket are enough", func(t *testing.T) {
		r := newAuthRig(t)
		r.write("credentials", "broken")
		for k, v := range full {
			r.env[k] = v
		}
		if out := r.ok("auth", "status", "--format", "json"); !strings.Contains(out, `"endpoint": "https://acct-1.r2.cloudflarestorage.com"`) || !strings.Contains(out, `"accessKeyId": "env"`) {
			t.Fatalf("got %s", out)
		}
	})
}

func TestAMissingProfileIsAnError(t *testing.T) {
	r := newAuthRig(t)
	r.fails([]string{`no profile "work"`, "kikitori auth login --profile work"}, "list-meetings", "--profile", "work")
	r.fails([]string{"Run `kikitori auth login`"}, "list-meetings")
	if out := r.ok("auth", "status", "--format", "json"); !strings.Contains(out, `"configured": false`) {
		t.Fatalf("got %s", out)
	}

	r.write("credentials", r.bothText())
	for _, args := range [][]string{{"list-meetings"}, {"verify"}, {"auth", "status"}, {"auth", "logout"}} {
		r.fails([]string{`no profile "wrok"`, "Saved profiles: default, work"}, append(args, "--profile", "wrok")...)
	}
	r.env["KIKITORI_PROFILE"] = "wrok"
	r.fails([]string{"Saved profiles: default, work"}, "list-meetings")
	r.env["KIKITORI_PROFILE"] = "a b"
	r.fails([]string{"KIKITORI_PROFILE: a profile name"}, "list-meetings")

	delete(r.env, "KIKITORI_PROFILE")
	r.write("credentials", r.profileText("work", "work-meetings", workKey, workSecret))
	r.fails([]string{`no profile "default"`, "Saved profiles: work"}, "list-meetings")
	r.fails([]string{"Saved profiles: work"}, "auth", "logout")
}

func TestBrokenOrIncompleteFiles(t *testing.T) {
	r := newAuthRig(t)
	r.write("credentials", "[default]\n"+defaultSecret+"\n")
	for _, args := range [][]string{{"list-meetings"}, {"auth", "status"}, {"auth", "list"}, {"auth", "logout"}} {
		r.fails([]string{r.path("credentials") + ", line 2: "}, args...)
	}
	if code, _, stderr := r.login("meetings", defaultKey, defaultSecret); code != 1 || !strings.Contains(stderr, "line 2: ") {
		t.Fatalf("exit %d: %s", code, stderr)
	}

	r.write("credentials", "[default]\nendpoint = "+r.url+"\nsecret_access_key = "+defaultSecret+
		"\n[both]\nendpoint = "+r.url+"/a\nbucket = b\n")
	r.fails([]string{`profile "default"`, "lacks the bucket at the end of endpoint, access_key_id."}, "list-meetings")
	r.fails([]string{`profile "both"`, "Delete the `bucket` line"}, "list-meetings", "--profile", "both")
	if out := r.ok("auth", "list"); strings.Count(out, "not complete") != 2 {
		t.Fatalf("got %s", out)
	}

	r.write("credentials", "[default]\nendpoint = "+r.url+"\nbucket = meetings\naccess_key_id = "+defaultKey+"\nsecret_access_key = "+defaultSecret+"\n")
	if got := r.titleFrom(); got != "Weekly sync" {
		t.Fatalf("got %s", got)
	}
}

func TestLoginSavesOnlyWhatConnects(t *testing.T) {
	r := newAuthRig(t)
	before := "# mine\n" + r.bothText()
	r.write("credentials", before)
	code, _, stderr := r.login("work-meetings", "sk-wrong", "sk-other", "--profile", "work", "--overwrite")
	if code != 1 || !strings.Contains(stderr, "nothing was saved") || r.read(r.path("credentials")) != before {
		t.Fatalf("exit %d: %s", code, stderr)
	}
	for _, args := range [][]string{{"--profile", "a b"}, {"--profile", ""}, {"--bucket", "a/b"}} {
		if code, _, stderr := r.login("", workKey, workSecret, args...); code != 1 || r.read(r.path("credentials")) != before {
			t.Fatalf("%v: exit %d: %s", args, code, stderr)
		}
	}
}

func TestLoginWithoutATerminalReplacesOnlyWithOverwrite(t *testing.T) {
	r := newAuthRig(t)
	before := "# mine\n" + r.bothText()
	r.write("credentials", before)

	// The same values again are not a change, so a setup script can run twice.
	r.mustLogin("meetings", defaultKey, defaultSecret)
	r.mustLogin("work-meetings", workKey, workSecret, "--profile", "work")
	if got := r.read(r.path("credentials")); got != before {
		t.Fatalf("got:\n%s", got)
	}

	code, _, stderr := r.login("meetings", defaultKey, "sk-other")
	if code != 1 || !strings.Contains(stderr, "--overwrite") || r.read(r.path("credentials")) != before {
		t.Fatalf("exit %d: %s", code, stderr)
	}
	r.mustLogin("meetings", defaultKey, "sk-other", "--overwrite")
	if got := r.read(r.path("credentials")); got != strings.Replace(before, defaultSecret, "sk-other", 1) {
		t.Fatalf("got:\n%s", got)
	}
}

func TestAuthAloneIsLogin(t *testing.T) {
	r := newAuthRig(t)
	code, _, stderr := r.run(strings.Join([]string{r.url, "work-meetings", workKey, workSecret, ""}, "\n"), "auth", "--profile", "work")
	if code != 0 || r.read(r.path("credentials")) != r.profileText("work", "work-meetings", workKey, workSecret) {
		t.Fatalf("exit %d: %s", code, stderr)
	}
	if code, _, stderr := r.run("", "auth", "lgoin"); code != 2 || !strings.Contains(stderr, "login, list, status, or logout") {
		t.Fatalf("exit %d: %s", code, stderr)
	}
	// A key without its option is not repeated.
	if code, _, _ := r.run("", "auth", "login", "sk-other"); code != 2 {
		t.Fatalf("exit %d", code)
	}
}

func TestLogoutDeletesOneProfile(t *testing.T) {
	r := newAuthRig(t)
	r.write("credentials", "# mine\n"+r.bothText())
	r.ok("auth", "logout", "--profile", "work")
	if got := r.read(r.path("credentials")); got != "# mine\n"+r.profileText("default", "meetings", defaultKey, defaultSecret) {
		t.Fatalf("got:\n%s", got)
	}
	r.ok("auth", "logout")
	if exists(r.path("credentials")) {
		t.Fatal("the file must go with its last profile")
	}
	r.ok("auth", "logout")
	r.fails([]string{"none is saved yet"}, "auth", "logout", "--profile", "work")
}

func TestOldConfigIsTheDefaultProfile(t *testing.T) {
	r := newAuthRig(t)
	r.write("config.json", r.oldConfig())
	if got := r.titleFrom(); got != "Weekly sync" {
		t.Fatalf("got %s", got)
	}
	if out := r.ok("auth", "list"); !strings.Contains(out, "default   meetings   set up\n") {
		t.Fatalf("got %s", out)
	}
	out := r.ok("auth", "status", "--format", "json")
	if !strings.Contains(out, `"configured": true`) || !strings.Contains(out, "config.json") {
		t.Fatalf("got %s", out)
	}
	r.fails([]string{"Saved profiles: default"}, "list-meetings", "--profile", "work")
	if exists(r.path("credentials")) {
		t.Fatal("reading must not move the settings")
	}
}

func TestLoginMovesTheOldConfig(t *testing.T) {
	t.Run("another profile", func(t *testing.T) {
		r := newAuthRig(t)
		r.write("config.json", r.oldConfig())
		out := r.mustLogin("work-meetings", workKey, workSecret, "--profile", "work")
		if !strings.Contains(out, "deleted "+r.path("config.json")) || exists(r.path("config.json")) {
			t.Fatalf("got %s", out)
		}
		if got := r.read(r.path("credentials")); got != r.bothText() {
			t.Fatalf("got:\n%s", got)
		}
	})
	t.Run("default, with the same values", func(t *testing.T) {
		r := newAuthRig(t)
		r.write("config.json", r.oldConfig())
		r.mustLogin("meetings", defaultKey, defaultSecret)
		if exists(r.path("config.json")) || r.titleFrom() != "Weekly sync" {
			t.Fatal("not moved")
		}
	})
	t.Run("a failed login moves nothing", func(t *testing.T) {
		r := newAuthRig(t)
		r.write("config.json", r.oldConfig())
		if code, _, _ := r.login("meetings", "sk-wrong", "sk-other", "--overwrite"); code != 1 {
			t.Fatalf("exit %d", code)
		}
		if exists(r.path("credentials")) || r.read(r.path("config.json")) != r.oldConfig() {
			t.Fatal("something changed")
		}
	})
	t.Run("the new file cannot be written", func(t *testing.T) {
		if runtime.GOOS == "windows" || os.Getuid() == 0 {
			t.Skip("needs a folder that refuses files")
		}
		r := newAuthRig(t)
		r.write("config.json", r.oldConfig())
		if err := os.Chmod(r.dir, 0o500); err != nil {
			t.Fatal(err)
		}
		defer func() { _ = os.Chmod(r.dir, 0o700) }()
		if code, _, _ := r.login("work-meetings", workKey, workSecret, "--profile", "work"); code != 1 || r.read(r.path("config.json")) != r.oldConfig() {
			t.Fatalf("exit %d", code)
		}
	})
	t.Run("broken JSON", func(t *testing.T) {
		r := newAuthRig(t)
		text := "{\n  \"secret_access_key\": " + defaultSecret + "\n}"
		r.write("config.json", text)
		code, _, stderr := r.login("meetings", defaultKey, defaultSecret)
		if code != 1 || !strings.Contains(stderr, "config.json, line 2: ") || r.read(r.path("config.json")) != text {
			t.Fatalf("exit %d: %s", code, stderr)
		}
	})
}

func TestOldConfigNextToTheNewFile(t *testing.T) {
	r := newAuthRig(t)
	r.write("config.json", r.oldConfig())
	r.write("credentials", r.profileText("default", "work-meetings", workKey, workSecret))
	code, stdout, stderr := r.run("", "list-meetings")
	if code != 0 || !strings.Contains(stdout, "Budget review") || !strings.Contains(stderr, r.path("config.json")+" is not used") {
		t.Fatalf("exit %d: out=%s err=%s", code, stdout, stderr)
	}
	r.ok("auth", "logout")
	// Without the empty file, config.json would be the default profile again.
	r.fails([]string{"none is saved yet"}, "list-meetings")
	if r.read(r.path("config.json")) != r.oldConfig() {
		t.Fatal("logout changed the file that is not used")
	}
}

func TestLogoutWithOnlyTheOldConfig(t *testing.T) {
	r := newAuthRig(t)
	r.write("config.json", r.oldConfig())
	r.fails([]string{"Saved profiles: default"}, "auth", "logout", "--profile", "work")
	r.ok("auth", "logout")
	if exists(r.path("config.json")) || exists(r.path("credentials")) {
		t.Fatal("a file is left")
	}
}

func TestNamedConfigFile(t *testing.T) {
	r := newAuthRig(t)
	r.write("credentials", r.profileText("default", "work-meetings", workKey, workSecret))
	named := filepath.Join(t.TempDir(), "mine.json")
	if err := os.WriteFile(named, []byte(r.oldConfig()), 0o600); err != nil {
		t.Fatal(err)
	}
	if got := r.titleFrom("--config", named); got != "Weekly sync" {
		t.Fatalf("got %s", got)
	}
	r.env["KIKITORI_CONFIG"] = named
	if got := r.titleFrom(); got != "Weekly sync" {
		t.Fatalf("got %s", got)
	}
	// The file stays where it is, and becomes a credentials file with the old settings as default.
	out := r.mustLogin("work-meetings", workKey, workSecret, "--profile", "work")
	if !strings.Contains(out, "old JSON format") || r.read(named) != r.bothText() {
		t.Fatalf("got %s\n%s", out, r.read(named))
	}
	if got := r.titleFrom("--profile", "work"); got != "Budget review" {
		t.Fatalf("got %s", got)
	}

	if err := os.WriteFile(named, []byte(r.oldConfig()), 0o600); err != nil {
		t.Fatal(err)
	}
	r.ok("auth", "logout")
	if exists(named) {
		t.Fatal("the file must go with its last profile")
	}
}

func TestOldAPITokenAsksForANewLogin(t *testing.T) {
	r := newAuthRig(t)
	r.write("config.json", `{"token": "sk-other", "bucket": "b"}`)
	r.fails([]string{"old Cloudflare API token", "kikitori auth login"}, "list-meetings")
	if out := r.ok("auth", "status", "--format", "json"); !strings.Contains(out, `"legacyTokenFound": true`) || !strings.Contains(out, `"configured": false`) {
		t.Fatalf("got %s", out)
	}
	r.mustLogin("meetings", defaultKey, defaultSecret)
	if exists(r.path("config.json")) || r.titleFrom() != "Weekly sync" {
		t.Fatal("not replaced")
	}
}

func TestStatusWarnsWhenOthersCanReadTheFile(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("Windows has no such mode")
	}
	r := newAuthRig(t)
	r.write("credentials", r.bothText())
	if err := os.Chmod(r.path("credentials"), 0o644); err != nil {
		t.Fatal(err)
	}
	if out := r.ok("auth", "status"); !strings.Contains(out, "chmod 600 "+r.path("credentials")) {
		t.Fatalf("got %s", out)
	}
	if out := r.ok("auth", "status", "--format", "json"); !strings.Contains(out, `"configPermInsecure": true`) {
		t.Fatalf("got %s", out)
	}
	r.mustLogin("meetings", defaultKey, defaultSecret)
	if out := r.ok("auth", "status"); strings.Contains(out, "chmod") {
		t.Fatalf("got %s", out)
	}
}

func TestAKeyIsNotLeftBehindALink(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("links need a permission on Windows")
	}
	r := newAuthRig(t)
	target := filepath.Join(t.TempDir(), "shared")
	if err := os.WriteFile(target, []byte(r.profileText("default", "meetings", defaultKey, defaultSecret)), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.MkdirAll(r.dir, 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(target, r.path("credentials")); err != nil {
		t.Fatal(err)
	}
	r.mustLogin("work-meetings", workKey, workSecret, "--profile", "work")
	if got := r.read(target); got != r.bothText() {
		t.Fatalf("got:\n%s", got)
	}
	r.ok("auth", "logout", "--profile", "work")
	r.ok("auth", "logout")
	if exists(target) || exists(r.path("credentials")) {
		t.Fatal("a file is left")
	}
}
