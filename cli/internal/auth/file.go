package auth

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"runtime"
	"strings"
)

// Location says where the profiles are saved.
type Location struct {
	File string
	// Old is the config.json of version 0.8 and before, which held one bucket. It is read as the
	// default profile while File does not exist. Empty when the user named the file.
	Old string
}

// Locate finds the file: the --config option, KIKITORI_CONFIG, then kikitori/credentials in
// XDG_CONFIG_HOME or ~/.config.
func Locate(option string, getenv func(string) string) (Location, error) {
	for _, named := range []string{option, getenv("KIKITORI_CONFIG")} {
		if named = strings.TrimSpace(named); named != "" {
			return Location{File: named}, nil
		}
	}
	base := strings.TrimSpace(getenv("XDG_CONFIG_HOME"))
	if base == "" {
		home := strings.TrimSpace(getenv("HOME"))
		if home == "" {
			var err error
			if home, err = os.UserHomeDir(); err != nil {
				return Location{}, fmt.Errorf("cannot find your home folder. Set HOME, or pass --config PATH: %w", err)
			}
		}
		base = filepath.Join(home, ".config")
	}
	dir := filepath.Join(base, "kikitori")
	return Location{File: filepath.Join(dir, "credentials"), Old: filepath.Join(dir, "config.json")}, nil
}

// File is a credentials file, or the old config.json read as one.
type File struct {
	Path     string
	Exists   bool
	Mode     os.FileMode
	Insecure bool // others on this computer can read it
	// OldToken is true for a config.json with the account-wide API token of version 0.5, which is not used.
	OldToken bool
	// Leftover is a config.json that is ignored because File exists.
	Leftover string

	creds *credentials
	json  bool // it is in the format of the old config.json
}

// Names lists the saved profiles in the order of the file.
func (f File) Names() []string { return f.creds.names() }

// Profile finds a saved profile.
func (f File) Profile(name string) (Profile, bool) { return f.creds.profile(name) }

// Read reads the file, or the old config.json when there is no file yet.
func (l Location) Read() (File, error) {
	f, err := readFile(l.File)
	if err != nil || l.Old == "" {
		return f, err
	}
	if !f.Exists {
		if old, err := readFile(l.Old); err != nil || old.Exists {
			return old, err
		}
		return f, nil
	}
	if _, err := os.Stat(l.Old); err == nil {
		f.Leftover = l.Old
	}
	return f, nil
}

func readFile(path string) (File, error) {
	f := File{Path: path, creds: &credentials{}}
	info, err := os.Stat(path)
	if errors.Is(err, os.ErrNotExist) {
		return f, nil
	}
	if err != nil {
		return f, fmt.Errorf("cannot open the credentials file: %w", err)
	}
	f.Exists = true
	f.Mode = info.Mode().Perm()
	f.Insecure = runtime.GOOS != "windows" && f.Mode&0o077 != 0
	data, err := os.ReadFile(path)
	if err != nil {
		return f, fmt.Errorf("cannot read the credentials file: %w", err)
	}
	var creds *credentials
	if f.json = isJSON(data); f.json {
		creds, f.OldToken, err = parseOldConfig(data)
	} else {
		creds, err = parseCredentials(string(data))
	}
	if err != nil {
		return f, fmt.Errorf("%s, %w", path, err)
	}
	f.creds = creds
	return f, nil
}

// isJSON tells the old config.json from a credentials file, which never starts with a brace.
func isJSON(data []byte) bool {
	data = bytes.TrimSpace(bytes.TrimPrefix(data, []byte("\ufeff")))
	return len(data) > 0 && data[0] == '{'
}

// parseOldConfig reads config.json as a credentials file with one profile, default.
func parseOldConfig(data []byte) (creds *credentials, oldToken bool, err error) {
	var old struct {
		Endpoint        string `json:"endpoint"`
		AccountID       string `json:"account_id"`
		Bucket          string `json:"bucket"`
		AccessKeyID     string `json:"access_key_id"`
		SecretAccessKey string `json:"secret_access_key"`
		Jurisdiction    string `json:"jurisdiction"`
		Token           string `json:"token"`
	}
	data = bytes.TrimPrefix(data, []byte("\ufeff"))
	if err := json.Unmarshal(data, &old); err != nil {
		// The message of json can quote a value, so only the place is kept.
		offset := int64(0)
		var syntax *json.SyntaxError
		var kind *json.UnmarshalTypeError
		if errors.As(err, &syntax) {
			offset = syntax.Offset
		} else if errors.As(err, &kind) {
			offset = kind.Offset
		}
		line := bytes.Count(data[:min(offset, int64(len(data)))], []byte("\n")) + 1
		return nil, false, &lineError{line, "this is not valid JSON. Fix it, or delete the file and run `kikitori auth login`"}
	}
	trim := strings.TrimSpace
	p := Profile{
		Endpoint:        trim(old.Endpoint),
		Bucket:          trim(old.Bucket),
		AccessKeyID:     trim(old.AccessKeyID),
		SecretAccessKey: trim(old.SecretAccessKey),
	}
	if p.Endpoint == "" && trim(old.AccountID) != "" {
		if p.Endpoint, err = DefaultR2Endpoint(old.AccountID, old.Jurisdiction); err != nil {
			return nil, false, err
		}
	}
	// The bucket goes into the endpoint. A separate one was the one in use.
	if parsed, err := ParseEndpointURL(p.Endpoint); err == nil && p.Bucket != "" {
		p.Endpoint = parsed.BaseEndpoint
		if joined, err := NewProfile(Connection{Endpoint: p.Endpoint, Bucket: p.Bucket}); err == nil {
			p.Endpoint, p.Bucket = joined.Endpoint, ""
		}
	}
	creds, err = (&credentials{}).with(DefaultProfile, p)
	return creds, trim(old.Token) != "" && (p.AccessKeyID == "" || p.SecretAccessKey == ""), err
}

// Saved says what Save did with an old config.json.
type Saved struct {
	MovedFrom string // its profile is in the file now, and it is deleted
	NotErased error  // its profile is in the file now, but it could not be deleted
	Converted bool   // the file itself was one, and is a credentials file now
}

// Save writes one profile and leaves the others alone. The first save moves an old config.json into
// the file, and deletes it only after the new file was read back.
func (l Location) Save(name string, p Profile) (Saved, error) {
	f, err := l.Read()
	if err != nil {
		return Saved{}, err
	}
	next, err := f.creds.with(name, p)
	if err != nil {
		return Saved{}, err
	}
	if err := writeFile(l.File, next.text()); err != nil {
		return Saved{}, err
	}
	if !f.Exists || f.Path == l.File {
		return Saved{Converted: f.json}, nil
	}
	if err := deleteFile(f.Path); err != nil {
		return Saved{NotErased: err}, nil
	}
	return Saved{MovedFrom: f.Path}, nil
}

// Remove deletes one profile and leaves the others alone. The file goes with its last profile, but an
// empty one stays while there is a config.json, which would become the default profile again.
func (l Location) Remove(name string) (fileDeleted bool, err error) {
	f, err := l.Read()
	if err != nil {
		return false, err
	}
	next, err := f.creds.without(name)
	if err != nil {
		return false, err
	}
	if len(next.sections) > 0 || f.Leftover != "" {
		return false, writeFile(f.Path, next.text())
	}
	if err := deleteFile(f.Path); err != nil {
		return false, fmt.Errorf("cannot delete the credentials file: %w", err)
	}
	return true, nil
}

// deleteFile deletes path, and what it points to when it is a link: the keys are there.
func deleteFile(path string) error {
	target, err := filepath.EvalSymlinks(path)
	if err != nil {
		target = path
	}
	for _, p := range []string{target, path} {
		if err := os.Remove(p); err != nil && !errors.Is(err, os.ErrNotExist) {
			return err
		}
	}
	return nil
}

// writeFile replaces path in one step, with mode 0600 in a folder of mode 0700, and reads it back.
func writeFile(path, text string) error {
	// A link stays a link, so that no copy of the keys is left where it points.
	if target, err := filepath.EvalSymlinks(path); err == nil {
		path = target
	}
	if err := replaceFile(path, text); err != nil {
		return fmt.Errorf("cannot save the credentials file: %w", err)
	}
	if data, err := os.ReadFile(path); err != nil || string(data) != text {
		return fmt.Errorf("the credentials file is not what was written. Look at %s", path)
	}
	return nil
}

func replaceFile(path, text string) error {
	dir := filepath.Dir(path)
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return err
	}
	tmp, err := os.CreateTemp(dir, ".credentials-*")
	if err != nil {
		return err
	}
	_, err = tmp.WriteString(text)
	err = errors.Join(tmp.Chmod(0o600), err, tmp.Sync(), tmp.Close())
	if err == nil {
		err = os.Rename(tmp.Name(), path)
	}
	if err != nil {
		_ = os.Remove(tmp.Name())
		return err
	}
	// Some filesystems change the mode in the rename.
	_ = os.Chmod(path, 0o600)
	return nil
}
