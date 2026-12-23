package cli

import (
	"context"
	"errors"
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
	env.print("Bucket: %s", conn.Bucket)
	env.print("Status: connected")
	env.print("Saved profile %q in %s%s", name, loc.File, mode)
	for _, line := range serverLines(conn) {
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

// The page that https://developers.cloudflare.com/r2/api/tokens/ starts from. The app opens it too.
const cloudflarePage = "https://dash.cloudflare.com/?to=/:account/r2/overview"

// The steps of the app, with the permission that is enough here.
const loginSteps = `Connect a bucket of Cloudflare R2

  1. Open R2 in Cloudflare, and select Manage next to API Tokens.
     ` + cloudflarePage + `
  2. Select Create User API token.
     Permissions: Object Read only. Bucket: Apply to specific buckets only, with the one you use.
     This command only reads, so it does not need the Object Read & Write of the kikitori app.
     A key with that permission works too, but one that only reads is safer.
  3. Paste the Access Key ID and the Secret Access Key below.
     Do not use the Token value. The Secret Access Key is shown only once.
`

// Scripts pipe the values in this order, which is older than the order of the questions.
const pipedOrder = "Without a terminal, the values are read in this order: S3 Endpoint URL, Bucket (only when the URL has none), Access Key ID, Secret Access Key"

type loginValue struct {
	field  auth.Field
	option string
	prompt string
	hidden bool
	value  string
}

// readConnection takes the values from the options, and asks for the others. A value that is surely
// wrong is not sent: a terminal is asked for it again, and anything else gets an error.
func readConnection(parsed parsedArgs, prompter *auth.Prompter, env Env) (auth.Connection, error) {
	var (
		// Hidden too, because the secret is easily pasted here.
		id       = &loginValue{field: auth.FieldAccessKeyID, option: "access-key-id", prompt: "Access Key ID (hidden): ", hidden: true}
		secret   = &loginValue{field: auth.FieldSecretAccessKey, option: "secret-access-key", prompt: "Secret Access Key (hidden): ", hidden: true}
		endpoint = &loginValue{field: auth.FieldEndpoint, option: "endpoint", prompt: "S3 Endpoint URL (at the bottom of the same page): "}
		bucket   = &loginValue{field: auth.FieldBucket, option: "bucket", prompt: "Bucket: "}
	)
	values := []*loginValue{endpoint, bucket, id, secret}
	for _, v := range values {
		v.value = strings.TrimSpace(parsed.opt(v.option))
	}
	for _, v := range values {
		if m := auth.FindMistake(v.field, v.value, endpoint.value); m != auth.NoMistake {
			return auth.Connection{}, fmt.Errorf("--%s: %s", v.option, m.Text(v.field))
		}
	}
	if prompter.IsTTY() {
		values = []*loginValue{id, secret, endpoint, bucket}
		if id.value == "" || secret.value == "" || endpoint.value == "" {
			_, _ = fmt.Fprint(env.Stderr, loginSteps+"\n")
		}
	}
	var server auth.ParsedEndpoint
	for _, v := range values {
		if v.value == "" && !(v == bucket && server.Bucket != "") {
			if err := askFor(v, endpoint.value, v == secret && parsed.flag("secret-stdin"), prompter, env); err != nil {
				return auth.Connection{}, err
			}
		}
		if v == endpoint {
			var err error
			if server, err = auth.ParseEndpointURL(v.value); err != nil {
				return auth.Connection{}, err
			}
		}
	}
	conn := auth.Connection{Endpoint: server.BaseEndpoint, AccountID: server.AccountID, Bucket: bucket.value,
		AccessKeyID: id.value, SecretAccessKey: secret.value}
	if conn.Bucket == "" {
		conn.Bucket = server.Bucket
	}
	return conn, nil
}

func askFor(v *loginValue, endpoint string, fromAllOfStdin bool, prompter *auth.Prompter, env Env) error {
	for {
		var err error
		if fromAllOfStdin {
			var data []byte
			data, err = io.ReadAll(env.Stdin)
			v.value = strings.TrimSpace(string(data))
		} else {
			v.value, err = prompter.ReadPasted(v.prompt, v.hidden)
		}
		if err != nil {
			return fmt.Errorf("cannot read the %s: %w", v.field, err)
		}
		problem := auth.FindMistake(v.field, v.value, endpoint).Text(v.field)
		if v.value == "" {
			problem = fmt.Sprintf("The %s is empty.", v.field)
		}
		switch {
		case problem == "":
			return nil
		case prompter.IsTTY() && !fromAllOfStdin:
			_, _ = fmt.Fprintf(env.Stderr, "  %s\n", problem)
		case v.field == auth.FieldEndpoint:
			return fmt.Errorf("%s\n%s", problem, pipedOrder)
		default:
			return errors.New(problem)
		}
	}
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
	_, _ = fmt.Fprintln(table, "PROFILE\tBUCKET\tSTATUS")
	for _, it := range items {
		bucket := it.Bucket
		if bucket == "" {
			bucket = "-"
		}
		status := "set up"
		if !it.Configured {
			status = "not complete; see `kikitori auth status --profile " + it.Profile + "`"
		}
		_, _ = fmt.Fprintf(table, "%s\t%s\t%s\n", it.Profile, bucket, status)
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
	if resolved.Bucket != "" {
		env.print("Bucket: %s", resolved.Bucket)
	}
	if problem == nil {
		env.print("Status: set up (`kikitori verify` checks the connection)")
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
	for _, line := range serverLines(resolved.Connection) {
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

func serverLines(conn auth.Connection) []string {
	var lines []string
	for _, item := range [][2]string{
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
