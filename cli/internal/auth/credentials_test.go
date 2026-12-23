package auth

import (
	"strings"
	"testing"
)

const handWritten = `# My buckets

[default]
endpoint = https://acct-1.r2.cloudflarestorage.com/meetings
access_key_id = ak-default
secret_access_key = sk-default
# made in December
color=blue

; the other account
[work]
  endpoint=https://acct-2.r2.cloudflarestorage.com
bucket = work-meetings
note = mine
access_key_id = ak-work
secret_access_key = sk=with/signs+and#hash

# end of file
`

func mustParse(t *testing.T, text string) *credentials {
	t.Helper()
	c, err := parseCredentials(text)
	if err != nil {
		t.Fatalf("parse: %v", err)
	}
	return c
}

func TestParseHandWrittenCredentials(t *testing.T) {
	c := mustParse(t, handWritten)
	if got := strings.Join(c.names(), ","); got != "default,work" {
		t.Fatalf("names: %s", got)
	}
	work, _ := c.profile("work")
	want := Profile{"https://acct-2.r2.cloudflarestorage.com", "work-meetings", "ak-work", "sk=with/signs+and#hash"}
	if work != want {
		t.Fatalf("got %+v", work)
	}
	if c.text() != handWritten {
		t.Fatal("reading changed the text")
	}
}

func TestWithChangesOnlyItsProfile(t *testing.T) {
	next, err := mustParse(t, handWritten).with("work", Profile{
		Endpoint: "https://acct-2.r2.cloudflarestorage.com/new-meetings", AccessKeyID: "ak-new", SecretAccessKey: "sk-new",
	})
	if err != nil {
		t.Fatal(err)
	}
	want := strings.NewReplacer(
		"  endpoint=https://acct-2.r2.cloudflarestorage.com\nbucket = work-meetings\n", "  endpoint= https://acct-2.r2.cloudflarestorage.com/new-meetings\n",
		"ak-work", "ak-new",
		"sk=with/signs+and#hash", "sk-new",
	).Replace(handWritten)
	if next.text() != want {
		t.Fatalf("got:\n%s", next.text())
	}
}

func TestWithAddsProfilesAndKeys(t *testing.T) {
	p := Profile{Endpoint: "https://acct-3.r2.cloudflarestorage.com/b", AccessKeyID: "ak", SecretAccessKey: "sk"}
	body := "endpoint = https://acct-3.r2.cloudflarestorage.com/b\naccess_key_id = ak\nsecret_access_key = sk\n"
	for _, tc := range []struct{ name, before, want string }{
		{"empty file", "", "[new]\n" + body},
		{"after a profile", "[a]\nk = v\n", "[a]\nk = v\n\n[new]\n" + body},
		{"no line end", "[a]\nk = v", "[a]\nk = v\n\n[new]\n" + body},
		{"only a name", "[new]\n\n[a]\nk = v\n", "[new]\n" + body + "\n[a]\nk = v\n"},
		{"some keys, no line end", "[new]\n# c\naccess_key_id = old", "[new]\n# c\naccess_key_id = ak\nendpoint = https://acct-3.r2.cloudflarestorage.com/b\nsecret_access_key = sk\n"},
		{"Windows line ends", "[a]\r\nk = v\r\n", strings.ReplaceAll("[a]\nk = v\n\n[new]\n"+body, "\n", "\r\n")},
		{"Windows byte order mark", "\ufeff[a]\nk = v\n", "[a]\nk = v\n\n[new]\n" + body},
	} {
		t.Run(tc.name, func(t *testing.T) {
			next, err := mustParse(t, tc.before).with("new", p)
			if err != nil {
				t.Fatal(err)
			}
			if next.text() != tc.want {
				t.Fatalf("got:\n%q\nwant:\n%q", next.text(), tc.want)
			}
		})
	}
}

// A value with a line end could write another profile.
func TestWithRefusesValuesOfTwoLines(t *testing.T) {
	_, err := (&credentials{}).with("a", Profile{SecretAccessKey: "sk-hidden\n[b]"})
	if err == nil || strings.Contains(err.Error(), "sk-hidden") {
		t.Fatalf("got %v", err)
	}
}

func TestWithoutRemovesOnlyItsProfile(t *testing.T) {
	for _, tc := range []struct{ name, before, remove, want string }{
		{"first", handWritten, "default", "# My buckets\n\n" + handWritten[strings.Index(handWritten, "; the other"):]},
		{"last, keeps the comment at the end", handWritten, "work", handWritten[:strings.Index(handWritten, "[work]")] + "# end of file\n"},
		{"last", "[a]\nk = v\n\n[b]\nk = v\n", "b", "[a]\nk = v\n"},
		{"a commented-out key goes too", "[a]\nk = v\n# old = v\n\n[b]\nk = v\n", "a", "[b]\nk = v\n"},
		{"a comment of the next one stays", "[a]\nk = v\n# about b\n[b]\nk = v\n", "a", "# about b\n[b]\nk = v\n"},
		{"a commented-out key at the end goes too", "[a]\nk = v\n[b]\nk = v\n# old = v\n", "b", "[a]\nk = v\n"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			next, err := mustParse(t, tc.before).without(tc.remove)
			if err != nil {
				t.Fatal(err)
			}
			if next.text() != tc.want {
				t.Fatalf("got:\n%s\nwant:\n%s", next.text(), tc.want)
			}
		})
	}
}

func TestBrokenCredentialsNameTheLineButNotTheText(t *testing.T) {
	for _, tc := range []struct{ name, text, want string }{
		{"no equals sign", "[a]\n\nHIDDEN\n", "line 3: "},
		{"no key", "[a]\n= HIDDEN\n", "line 2: "},
		{"no profile above", "# c\nHIDDEN = HIDDEN\n", "line 2: "},
		{"open bracket", "[HIDDEN\n", "line 1: "},
		{"text after the bracket", "[a] HIDDEN\n", "line 1: "},
		{"bad name", "[a HIDDEN]\n", "line 1: "},
		{"empty name", "[]\n", "line 1: "},
		{"same key twice", "[a]\nHIDDEN = 1\nHIDDEN = 2\n", "line 3: this key is already on line 2"},
		{"same profile twice", "[a]\nk = v\n[b]\n[a]\n", `line 4: the profile "a" is already on line 1`},
	} {
		t.Run(tc.name, func(t *testing.T) {
			_, err := parseCredentials(tc.text)
			if err == nil || !strings.HasPrefix(err.Error(), tc.want) || strings.Contains(err.Error(), "HIDDEN") {
				t.Fatalf("got %v", err)
			}
		})
	}
}

func TestProfileNames(t *testing.T) {
	for name, ok := range map[string]bool{
		"default": true, "Work-2_a.b": true, "": false, "a b": false, "a/b": false, "a]": false, "仕事": false,
	} {
		if got := CheckProfileName(name) == nil; got != ok {
			t.Errorf("%q: got %v", name, got)
		}
	}
}
