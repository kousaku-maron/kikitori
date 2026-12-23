package auth

import (
	"fmt"
	"strings"
)

// Reason says why a connection was chosen. The values are in the JSON of `auth status` and `verify`.
type Reason string

const (
	FromFlag    Reason = "flag"            // --profile
	FromEnvKeys Reason = "env_credentials" // KIKITORI_R2_..., and no profile
	FromEnvName Reason = "env_profile"     // KIKITORI_PROFILE
	FromDefault Reason = "default"
)

// Resolved is the connection to use, and where it comes from: one profile, or the environment
// variables, and never a mix of them.
type Resolved struct {
	Connection
	Profile string // empty with FromEnvKeys
	Reason  Reason
	File    File

	missing []string // the keys that the profile lacks
	unsaved bool     // the default profile is not in the file
}

// ChooseProfile names the profile to use: --profile, KIKITORI_PROFILE, or default.
func ChooseProfile(flag *string, getenv func(string) string) (string, Reason, error) {
	name, reason, source := DefaultProfile, FromDefault, ""
	if flag != nil {
		name, reason, source = strings.TrimSpace(*flag), FromFlag, "--profile"
	} else if env := strings.TrimSpace(getenv("KIKITORI_PROFILE")); env != "" {
		name, reason, source = env, FromEnvName, "KIKITORI_PROFILE"
	}
	if err := CheckProfileName(name); err != nil {
		return "", "", fmt.Errorf("%s: %w", source, err)
	}
	return name, reason, nil
}

// Resolve chooses the connection: --profile, the KIKITORI_R2_... variables, KIKITORI_PROFILE, default.
// A name that is not saved is an error. Only a missing default profile is not, so that `auth status`
// can show it; Validate refuses it.
func Resolve(l Location, flag *string, getenv func(string) string) (Resolved, error) {
	if flag == nil {
		conn, set, err := envConnection(getenv)
		if err != nil {
			return Resolved{}, err
		}
		if set {
			// The file does not matter here, not even a broken one. `auth status` still shows its path.
			f, _ := l.Read()
			f.Leftover = ""
			return Resolved{Connection: conn, Reason: FromEnvKeys, File: f}, nil
		}
	}
	name, reason, err := ChooseProfile(flag, getenv)
	if err != nil {
		return Resolved{}, err
	}
	f, err := l.Read()
	if err != nil {
		return Resolved{}, err
	}
	r := Resolved{Profile: name, Reason: reason, File: f}
	p, ok := f.Profile(name)
	if !ok {
		r.unsaved = true
		if reason == FromDefault {
			return r, nil
		}
		return r, r.Validate()
	}
	r.Connection, r.missing, err = p.connect()
	if err != nil {
		return r, fmt.Errorf("profile %q in %s: %w", name, f.Path, err)
	}
	return r, nil
}

// Validate tells what to do when the connection cannot be used.
func (r Resolved) Validate() error {
	switch {
	case r.File.OldToken && r.Profile == DefaultProfile:
		return fmt.Errorf("%s holds an old Cloudflare API token, which is no longer used. Create an R2 API token for one bucket, and run `kikitori auth login`", r.File.Path)
	case r.unsaved:
		return NoProfile(r.File, r.Profile)
	case len(r.missing) > 0:
		return fmt.Errorf("profile %q in %s lacks %s. Add it there, or run `kikitori auth login --profile %s`",
			r.Profile, r.File.Path, strings.Join(r.missing, ", "), r.Profile)
	}
	return nil
}

// NoProfile is the error for a name that is not saved. It lists the names that are.
func NoProfile(f File, name string) error {
	names := f.Names()
	if len(names) == 0 {
		login := "kikitori auth login"
		if name != DefaultProfile {
			login += " --profile " + name
		}
		return fmt.Errorf("there is no profile %q, and none is saved yet. Run `%s`", name, login)
	}
	return fmt.Errorf("there is no profile %q. Saved profiles: %s. Choose one with --profile, or run `kikitori auth login --profile %s`",
		name, strings.Join(names, ", "), name)
}

// EnvKeysSet reports whether any KIKITORI_R2_... variable is set.
func EnvKeysSet(getenv func(string) string) bool {
	for _, name := range []string{
		"KIKITORI_R2_ENDPOINT", "KIKITORI_R2_ACCOUNT_ID", "KIKITORI_R2_BUCKET", "KIKITORI_R2_JURISDICTION",
		"KIKITORI_R2_ACCESS_KEY_ID", "KIKITORI_R2_SECRET_ACCESS_KEY",
	} {
		if strings.TrimSpace(getenv(name)) != "" {
			return true
		}
	}
	return false
}

// envConnection reads the connection from the KIKITORI_R2_... variables. Some of them without the
// others are an error, so that no value of a file is mixed in.
func envConnection(getenv func(string) string) (conn Connection, set bool, err error) {
	if !EnvKeysSet(getenv) {
		return Connection{}, false, nil
	}
	env := func(name string) string { return strings.TrimSpace(getenv(name)) }
	conn = Connection{
		AccountID:       env("KIKITORI_R2_ACCOUNT_ID"),
		Bucket:          env("KIKITORI_R2_BUCKET"),
		AccessKeyID:     env("KIKITORI_R2_ACCESS_KEY_ID"),
		SecretAccessKey: env("KIKITORI_R2_SECRET_ACCESS_KEY"),
	}
	var missing []string
	if endpoint := env("KIKITORI_R2_ENDPOINT"); endpoint != "" {
		parsed, err := ParseEndpointURL(endpoint)
		if err != nil {
			return conn, true, fmt.Errorf("KIKITORI_R2_ENDPOINT: %w", err)
		}
		conn.Endpoint = parsed.BaseEndpoint
		if conn.AccountID == "" {
			conn.AccountID = parsed.AccountID
		}
		if conn.Bucket == "" {
			conn.Bucket = parsed.Bucket
		}
	} else if conn.AccountID != "" {
		if conn.Endpoint, err = DefaultR2Endpoint(conn.AccountID, env("KIKITORI_R2_JURISDICTION")); err != nil {
			return conn, true, fmt.Errorf("KIKITORI_R2_JURISDICTION: %w", err)
		}
	} else {
		missing = append(missing, "KIKITORI_R2_ENDPOINT")
	}
	if conn.Bucket == "" && conn.Endpoint != "" {
		missing = append(missing, "KIKITORI_R2_BUCKET")
	}
	if conn.AccessKeyID == "" {
		missing = append(missing, "KIKITORI_R2_ACCESS_KEY_ID")
	}
	if conn.SecretAccessKey == "" {
		missing = append(missing, "KIKITORI_R2_SECRET_ACCESS_KEY")
	}
	if len(missing) > 0 {
		return conn, true, fmt.Errorf("only some of the KIKITORI_R2_... variables are set. Set %s too, or pass --profile to use a saved profile",
			strings.Join(missing, ", "))
	}
	return conn, true, nil
}
