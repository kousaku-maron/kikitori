package cli

import (
	"context"
	"fmt"
	"io"
	"runtime"
	"slices"
	"strings"
	"text/tabwriter"

	"github.com/kousaku-maron/kikitori/cli/internal/auth"
)

func (p parsedArgs) profileFlag() *string {
	if name, ok := p.options["profile"]; ok {
		return &name
	}
	return nil
}

// resolve chooses the connection of a command, and tells about a config.json that is not used.
func resolve(parsed parsedArgs, env Env) (auth.Resolved, error) {
	loc, err := auth.Locate(parsed.opt("config"), env.Getenv)
	if err != nil {
		return auth.Resolved{}, err
	}
	resolved, err := auth.Resolve(loc, parsed.profileFlag(), env.Getenv)
	noteLeftover(resolved.File, env)
	return resolved, err
}

func noteLeftover(f auth.File, env Env) {
	if f.Leftover != "" {
		env.note("%s is not used, because %s exists. It can still hold a key. Delete it when you no longer need it.", f.Leftover, f.Path)
	}
}

func runAuth(args []string, env Env) int {
	if slices.ContainsFunc(args, func(a string) bool { return a == "-h" || a == "--help" }) {
		_, _ = fmt.Fprintln(env.Stdout, usage)
		return 0
	}
	if len(args) == 0 || strings.HasPrefix(args[0], "-") {
		return runAuthLogin(args, env)
	}
	switch args[0] {
	case "login":
		return runAuthLogin(args[1:], env)
	case "list":
		return runAuthList(args[1:], env)
	case "status":
		return runAuthStatus(args[1:], env)
	case "logout":
		return runAuthLogout(args[1:], env)
	case "help":
		_, _ = fmt.Fprintln(env.Stdout, usage)
		return 0
	default:
		return env.fail(2, "unknown command `auth %s`. Use auth login, list, status, or logout", args[0])
	}
}

// parseAuthArgs refuses other arguments without quoting them: one can be a key without its option.
func parseAuthArgs(args []string, valueOpts, boolFlags map[string]bool) (parsedArgs, error) {
	parsed, err := parseArgs(args, valueOpts, boolFlags)
	if err == nil && len(parsed.positionals) > 0 {
		err = fmt.Errorf("the auth commands take only options, such as --profile NAME")
	}
	return parsed, err
}

func runAuthLogin(args []string, env Env) int {
	parsed, err := parseAuthArgs(args,
		map[string]bool{
			"profile":           true,
			"endpoint":          true,
			"bucket":            true,
			"access-key-id":     true,
			"secret-access-key": true,
			"config":            true,
		},
		map[string]bool{"secret-stdin": true, "overwrite": true},
	)
	if err != nil {
		return env.fail(2, "%v", err)
	}
	name, _, err := auth.ChooseProfile(parsed.profileFlag(), env.Getenv)
	if err != nil {
		return env.fail(1, "%v", err)
	}
	loc, err := auth.Locate(parsed.opt("config"), env.Getenv)
	if err != nil {
		return env.fail(1, "%v", err)
	}
	// A broken file stops here, before the questions.
	file, err := loc.Read()
	if err != nil {
		return env.fail(1, "%v", err)
	}
	noteLeftover(file, env)

	prompter := auth.NewPrompter(env.Stdin, env.Stderr)
	saved, exists := file.Profile(name)
	exists = exists && (saved.AccessKeyID != "" || saved.SecretAccessKey != "")
	mayReplace := !exists || parsed.flag("overwrite")
	if !mayReplace && prompter.IsTTY() {
		answer, err := prompter.ReadLine(fmt.Sprintf("Profile %q is already saved in %s. Replace it? [y/N]: ", name, file.Path))
		if err != nil {
			return env.fail(1, "%v", err)
		}
		if answer = strings.ToLower(answer); answer != "y" && answer != "yes" {
			return env.fail(1, "nothing was changed. To add another bucket, run `kikitori auth login --profile NAME`")
		}
		mayReplace = true
	}

	conn, err := readConnection(parsed, prompter, env)
	if err != nil {
		return env.fail(1, "%v", err)
	}
	profile, err := auth.NewProfile(conn)
	if err != nil {
		return env.fail(1, "%v", err)
	}
	if !mayReplace && !saved.Same(profile) {
		return env.fail(1, "profile %q is already saved in %s with other values. Pass --overwrite to replace it, or --profile NAME to add another one", name, file.Path)
	}
	if err := env.newClient(conn).Verify(context.Background()); err != nil {
		return env.fail(1, "the connection failed, so nothing was saved: %v", err)
	}
	result, err := loc.Save(name, profile)
	if err != nil {
		return env.fail(1, "%v", err)
	}

	mode := " (mode 0600)"
	if runtime.GOOS == "windows" {
		mode = ""
	}
	env.print("Connection: OK")
	env.print("Saved profile %q in %s%s", name, loc.File, mode)
	for _, line := range connectionLines(conn) {
		env.print("%s", line)
	}
	env.print("Access Key ID: %s", auth.MaskKey(conn.AccessKeyID))
	if result.MovedFrom != "" {
		env.print("Moved the old settings here, and deleted %s", result.MovedFrom)
	}
	if result.Converted {
		env.print("The file was in the old JSON format. It is a credentials file now, which version 0.8 and before cannot read.")
	}
	if result.NotErased != nil {
		env.note("the old settings are in the new file now, but the old file still holds the key. Delete it by hand: %v", result.NotErased)
	}
	if auth.EnvKeysSet(env.Getenv) {
		env.note("the KIKITORI_R2_... variables are set, so commands use them. Pass --profile %s to use this profile.", name)
	}
	return 0
}

// readConnection takes the values from the options, and asks for the others.
func readConnection(parsed parsedArgs, prompter *auth.Prompter, env Env) (auth.Connection, error) {
	ask := func(option, prompt, label string) (string, error) {
		value := strings.TrimSpace(parsed.opt(option))
		if value == "" {
			var err error
			if value, err = prompter.ReadLine(prompt); err != nil {
				return "", err
			}
		}
		if value == "" {
			return "", fmt.Errorf("the %s is empty", label)
		}
		return value, nil
	}
	var conn auth.Connection
	endpoint, err := ask("endpoint", "Endpoint URL (https://<ACCOUNT_ID>.r2.cloudflarestorage.com/<BUCKET>): ", "endpoint URL")
	if err != nil {
		return conn, err
	}
	parsedURL, err := auth.ParseEndpointURL(endpoint)
	if err != nil {
		return conn, err
	}
	conn.Endpoint, conn.AccountID, conn.Bucket = parsedURL.BaseEndpoint, parsedURL.AccountID, parsedURL.Bucket
	if conn.Bucket == "" || parsed.opt("bucket") != "" {
		if conn.Bucket, err = ask("bucket", "Bucket: ", "bucket name"); err != nil {
			return conn, err
		}
	}
	if conn.AccessKeyID, err = ask("access-key-id", "Access Key ID: ", "Access Key ID"); err != nil {
		return conn, err
	}
	conn.SecretAccessKey = strings.TrimSpace(parsed.opt("secret-access-key"))
	if conn.SecretAccessKey == "" {
		if parsed.flag("secret-stdin") {
			data, err := io.ReadAll(env.Stdin)
			if err != nil {
				return conn, fmt.Errorf("cannot read the Secret Access Key: %w", err)
			}
			conn.SecretAccessKey = strings.TrimSpace(string(data))
		} else if conn.SecretAccessKey, err = prompter.ReadSecret("Secret Access Key (hidden while you type): "); err != nil {
			return conn, err
		}
	}
	if conn.SecretAccessKey == "" {
		return conn, fmt.Errorf("the Secret Access Key is empty")
	}
	return conn, nil
}

func runAuthList(args []string, env Env) int {
	parsed, err := parseAuthArgs(args, map[string]bool{"format": true, "config": true}, map[string]bool{})
	if err != nil {
		return env.fail(2, "%v", err)
	}
	format, err := parseFormat(parsed.opt("format"), "text")
	if err != nil {
		return env.fail(2, "%v", err)
	}
	loc, err := auth.Locate(parsed.opt("config"), env.Getenv)
	if err != nil {
		return env.fail(1, "%v", err)
	}
	file, err := loc.Read()
	if err != nil {
		return env.fail(1, "%v", err)
	}
	noteLeftover(file, env)

	type item struct {
		Profile    string `json:"profile"`
		Bucket     string `json:"bucket,omitempty"`
		Configured bool   `json:"configured"`
	}
	items := []item{}
	for _, name := range file.Names() {
		// A profile that cannot be used is still listed, so that it can be found and fixed.
		r, err := auth.Resolve(loc, &name, env.Getenv)
		items = append(items, item{name, r.Bucket, err == nil && r.Validate() == nil})
	}
	if format == "json" {
		env.print("%s", encodeJSON(items))
		return 0
	}
	if len(items) == 0 {
		env.print("No profiles. Add one with `kikitori auth login`.")
		return 0
	}
	table := tabwriter.NewWriter(env.Stdout, 0, 0, 3, ' ', 0)
	_, _ = fmt.Fprintln(table, "PROFILE\tBUCKET")
	for _, it := range items {
		bucket := it.Bucket
		if bucket == "" {
			bucket = "-"
		}
		if !it.Configured {
			bucket += " (not complete; see `kikitori auth status --profile " + it.Profile + "`)"
		}
		_, _ = fmt.Fprintf(table, "%s\t%s\n", it.Profile, bucket)
	}
	_ = table.Flush()
	return 0
}

func runAuthStatus(args []string, env Env) int {
	parsed, err := parseAuthArgs(args, map[string]bool{"format": true, "profile": true, "config": true}, map[string]bool{})
	if err != nil {
		return env.fail(2, "%v", err)
	}
	format, err := parseFormat(parsed.opt("format"), "text")
	if err != nil {
		return env.fail(2, "%v", err)
	}
	resolved, err := resolve(parsed, env)
	if err != nil {
		return env.fail(1, "%v", err)
	}
	problem := resolved.Validate()
	mode := ""
	if resolved.File.Exists {
		mode = fmt.Sprintf("%04o", resolved.File.Mode)
	}

	if format == "json" {
		env.print("%s", encodeJSON(newStatusJSON(resolved, problem == nil, mode)))
		return 0
	}
	if problem == nil {
		env.print("Status: set up")
	} else {
		env.print("Status: not set up")
		env.print("Reason: %v", problem)
	}
	env.print("%s", profileLine(resolved))
	if resolved.File.Exists {
		env.print("Credentials file: %s (mode %s)", resolved.File.Path, mode)
		if resolved.File.Insecure {
			env.print("Warning: other users of this computer can read the file. Run `chmod 600 %s`", resolved.File.Path)
		}
	} else {
		env.print("Credentials file: %s (not created yet)", resolved.File.Path)
	}
	for _, line := range connectionLines(resolved.Connection) {
		env.print("%s", line)
	}
	if resolved.AccessKeyID != "" {
		env.print("Access Key ID: %s", auth.MaskKey(resolved.AccessKeyID))
	}
	if resolved.SecretAccessKey != "" {
		env.print("Secret Access Key: set")
	}
	return 0
}

type statusJSON struct {
	Configured         bool   `json:"configured"`
	ConfigPath         string `json:"configPath"`
	ConfigExists       bool   `json:"configExists"`
	ConfigMode         string `json:"configMode,omitempty"`
	ConfigPermInsecure bool   `json:"configPermInsecure"`
	Endpoint           string `json:"endpoint,omitempty"`
	AccountID          string `json:"accountId,omitempty"`
	Bucket             string `json:"bucket,omitempty"`
	AccessKeyIDMasked  string `json:"accessKeyIdMasked,omitempty"`
	LegacyTokenFound   bool   `json:"legacyTokenFound"`
	Sources            struct {
		Endpoint        string `json:"endpoint,omitempty"`
		Bucket          string `json:"bucket,omitempty"`
		AccessKeyID     string `json:"accessKeyId,omitempty"`
		SecretAccessKey string `json:"secretAccessKey,omitempty"`
	} `json:"sources"`
	Profile       string      `json:"profile,omitempty"`
	ProfileSource auth.Reason `json:"profileSource"`
}

func newStatusJSON(r auth.Resolved, configured bool, mode string) statusJSON {
	s := statusJSON{
		Configured:         configured,
		ConfigPath:         r.File.Path,
		ConfigExists:       r.File.Exists,
		ConfigMode:         mode,
		ConfigPermInsecure: r.File.Insecure,
		Endpoint:           r.Endpoint,
		AccountID:          r.AccountID,
		Bucket:             r.Bucket,
		AccessKeyIDMasked:  auth.MaskKey(r.AccessKeyID),
		LegacyTokenFound:   r.File.OldToken,
		Profile:            r.Profile,
		ProfileSource:      r.Reason,
	}
	// All values come from one place, but each keeps its own item.
	source := func(value string) string {
		switch {
		case value == "":
			return ""
		case r.Reason == auth.FromEnvKeys:
			return "env"
		default:
			return "file"
		}
	}
	s.Sources.Endpoint = source(r.Endpoint)
	s.Sources.Bucket = source(r.Bucket)
	s.Sources.AccessKeyID = source(r.AccessKeyID)
	s.Sources.SecretAccessKey = source(r.SecretAccessKey)
	return s
}

// profileLine says which profile is used, and why.
func profileLine(r auth.Resolved) string {
	switch r.Reason {
	case auth.FromEnvKeys:
		return "Profile: none (the KIKITORI_R2_... variables are used)"
	case auth.FromFlag:
		return "Profile: " + r.Profile + " (from --profile)"
	case auth.FromEnvName:
		return "Profile: " + r.Profile + " (from KIKITORI_PROFILE)"
	default:
		return "Profile: " + r.Profile + " (used when none is named)"
	}
}

func connectionLines(conn auth.Connection) []string {
	var lines []string
	for _, item := range [][2]string{
		{"Bucket", conn.Bucket},
		{"Endpoint", conn.Endpoint},
		{"Account ID", conn.AccountID},
	} {
		if item[1] != "" {
			lines = append(lines, item[0]+": "+item[1])
		}
	}
	return lines
}

func runAuthLogout(args []string, env Env) int {
	parsed, err := parseAuthArgs(args, map[string]bool{"profile": true, "config": true}, map[string]bool{})
	if err != nil {
		return env.fail(2, "%v", err)
	}
	name, reason, err := auth.ChooseProfile(parsed.profileFlag(), env.Getenv)
	if err != nil {
		return env.fail(1, "%v", err)
	}
	loc, err := auth.Locate(parsed.opt("config"), env.Getenv)
	if err != nil {
		return env.fail(1, "%v", err)
	}
	file, err := loc.Read()
	if err != nil {
		return env.fail(1, "%v", err)
	}
	noteLeftover(file, env)
	if _, ok := file.Profile(name); !ok {
		if reason == auth.FromDefault && len(file.Names()) == 0 {
			env.print("No profiles are saved. Nothing to delete.")
			return 0
		}
		return env.fail(1, "%v", auth.NoProfile(file, name))
	}
	fileDeleted, err := loc.Remove(name)
	if err != nil {
		return env.fail(1, "%v", err)
	}
	env.print("Deleted profile %q from %s", name, file.Path)
	if fileDeleted {
		env.print("It was the last one, so the file is deleted too.")
	}
	return 0
}
