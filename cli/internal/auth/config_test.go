package auth

import (
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
)

func TestSaveCreatesFileWith0600AndEnvOverrides(t *testing.T) {
	dir := t.TempDir()
	cfgPath := filepath.Join(dir, "kikitori", "config.json")

	err := Save(cfgPath, Config{
		Endpoint:        "https://acct-file.r2.cloudflarestorage.com",
		AccountID:       "acct-file",
		Bucket:          "file-bucket",
		AccessKeyID:     "file-ak",
		SecretAccessKey: "file-sk",
	})
	if err != nil {
		t.Fatalf("Save failed: %v", err)
	}

	if runtime.GOOS != "windows" {
		info, err := os.Stat(cfgPath)
		if err != nil {
			t.Fatalf("Stat failed: %v", err)
		}
		if info.Mode().Perm() != 0o600 {
			t.Fatalf("got perm %o, want 0600", info.Mode().Perm())
		}
		dirInfo, err := os.Stat(filepath.Dir(cfgPath))
		if err != nil {
			t.Fatalf("Stat dir failed: %v", err)
		}
		if dirInfo.Mode().Perm() != 0o700 {
			t.Fatalf("got dir perm %o, want 0700", dirInfo.Mode().Perm())
		}
	}

	// No env override: uses file values.
	got, err := Load(cfgPath, func(string) string { return "" })
	if err != nil {
		t.Fatalf("Load failed: %v", err)
	}
	if got.Endpoint != "https://acct-file.r2.cloudflarestorage.com" || got.Bucket != "file-bucket" || got.AccountID != "acct-file" {
		t.Fatalf("unexpected resolved config: %+v", got)
	}
	if err := got.Validate(); err != nil {
		t.Fatalf("Validate failed: %v", err)
	}

	// Env endpoint with bucket overrides endpoint, account ID, and bucket.
	env := map[string]string{
		"KIKITORI_R2_ENDPOINT": "https://acct-env.eu.r2.cloudflarestorage.com/env-bucket",
	}
	got, err = Load(cfgPath, func(k string) string { return env[k] })
	if err != nil {
		t.Fatalf("Load with env failed: %v", err)
	}
	if got.Endpoint != "https://acct-env.eu.r2.cloudflarestorage.com" {
		t.Fatalf("got endpoint %q", got.Endpoint)
	}
	if got.AccountID != "acct-env" {
		t.Fatalf("got account %q", got.AccountID)
	}
	if got.Bucket != "env-bucket" {
		t.Fatalf("got bucket %q", got.Bucket)
	}
	if got.AccessKeyID != "file-ak" || got.SecretAccessKey != "file-sk" {
		t.Fatalf("expected fallback to file keys, got %q / %q", got.AccessKeyID, got.SecretAccessKey)
	}
	if got.SourceEndpoint != "env" || got.SourceAccessKeyID != "file" {
		t.Fatalf("unexpected sources: %+v", got)
	}
}

func TestLegacyTokenConfigPromptsReauth(t *testing.T) {
	dir := t.TempDir()
	cfgPath := filepath.Join(dir, "config.json")
	if err := os.WriteFile(cfgPath, []byte(`{"token":"old-token","bucket":"b"}`), 0o600); err != nil {
		t.Fatal(err)
	}
	got, err := Load(cfgPath, func(string) string { return "" })
	if err != nil {
		t.Fatalf("Load failed: %v", err)
	}
	if !got.LegacyTokenFound {
		t.Fatalf("expected LegacyTokenFound=true")
	}
	err = got.Validate()
	if err == nil || !strings.Contains(err.Error(), "kikitori auth") {
		t.Fatalf("expected migration error mentioning kikitori auth, got %v", err)
	}
}

func TestDefaultConfigPathPriority(t *testing.T) {
	cases := []struct {
		env  map[string]string
		want string
	}{
		{
			env:  map[string]string{"KIKITORI_CONFIG": "/custom/path.json", "XDG_CONFIG_HOME": "/xdg", "HOME": "/home/u"},
			want: "/custom/path.json",
		},
		{
			env:  map[string]string{"XDG_CONFIG_HOME": "/xdg", "HOME": "/home/u"},
			want: filepath.Join("/xdg", "kikitori", "config.json"),
		},
		{
			env:  map[string]string{"HOME": "/home/u"},
			want: filepath.Join("/home/u", ".config", "kikitori", "config.json"),
		},
	}
	for _, tc := range cases {
		got, err := DefaultConfigPath(func(k string) string { return tc.env[k] })
		if err != nil {
			t.Fatalf("DefaultConfigPath error: %v", err)
		}
		if got != tc.want {
			t.Fatalf("got %q, want %q", got, tc.want)
		}
	}
}

func TestDeleteMissingIsIdempotent(t *testing.T) {
	removed, err := Delete(filepath.Join(t.TempDir(), "missing.json"))
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if removed {
		t.Fatalf("expected removed=false")
	}
}
