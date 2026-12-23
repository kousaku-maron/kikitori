package auth

import (
	"fmt"
	"slices"
	"strings"
)

// The keys of a profile in the credentials file.
const (
	keyEndpoint        = "endpoint"
	keyBucket          = "bucket"
	keyAccessKeyID     = "access_key_id"
	keySecretAccessKey = "secret_access_key"
)

type field struct{ key, value string }

func (p Profile) fields() []field {
	return []field{
		{keyEndpoint, p.Endpoint},
		{keyBucket, p.Bucket},
		{keyAccessKeyID, p.AccessKeyID},
		{keySecretAccessKey, p.SecretAccessKey},
	}
}

// credentials is the text of a credentials file: [name] lines, `key = value` lines, and lines that
// start with # or ;. It keeps every line as it was written, so a change of one profile leaves the
// comments, the unknown keys, and the other profiles alone.
type credentials struct {
	lines    []string // each with its line end
	sections []section
}

type section struct {
	name  string
	start int            // the [name] line
	end   int            // the line after the last one: the next [name], or the end of the file
	keys  map[string]int // the line of each key
}

// A lineError never quotes the line, which can hold a key.
type lineError struct {
	line    int // from 1
	message string
}

func (e *lineError) Error() string { return fmt.Sprintf("line %d: %s", e.line, e.message) }

func parseCredentials(text string) (*credentials, error) {
	c := &credentials{}
	for line := range strings.Lines(strings.TrimPrefix(text, "\ufeff")) {
		c.lines = append(c.lines, line)
	}
	for i, raw := range c.lines {
		fail := func(format string, args ...any) (*credentials, error) {
			return nil, &lineError{i + 1, fmt.Sprintf(format, args...)}
		}
		line := strings.TrimSpace(raw)
		if line == "" || isComment(line) {
			continue
		}
		if name, ok := strings.CutPrefix(line, "["); ok {
			name, ok = strings.CutSuffix(name, "]")
			if !ok {
				return fail("a profile must start with [name] on its own line")
			}
			if err := CheckProfileName(name); err != nil {
				return fail("%v", err)
			}
			if first := c.section(name); first != nil {
				return fail("the profile %q is already on line %d", name, first.start+1)
			}
			if n := len(c.sections); n > 0 {
				c.sections[n-1].end = i
			}
			c.sections = append(c.sections, section{name: name, start: i, end: len(c.lines), keys: map[string]int{}})
			continue
		}
		key, _, ok := strings.Cut(line, "=")
		key = strings.TrimSpace(key)
		if !ok || key == "" {
			return fail("write [name], `key = value`, or a comment that starts with #")
		}
		if len(c.sections) == 0 {
			return fail("write [name] above the first `key = value`")
		}
		keys := c.sections[len(c.sections)-1].keys
		if first, ok := keys[key]; ok {
			return fail("this key is already on line %d", first+1)
		}
		keys[key] = i
	}
	return c, nil
}

func isComment(line string) bool {
	line = strings.TrimSpace(line)
	return strings.HasPrefix(line, "#") || strings.HasPrefix(line, ";")
}

func isBlank(line string) bool { return strings.TrimSpace(line) == "" }

func (c *credentials) text() string { return strings.Join(c.lines, "") }

func (c *credentials) names() []string {
	names := make([]string, len(c.sections))
	for i, s := range c.sections {
		names[i] = s.name
	}
	return names
}

func (c *credentials) section(name string) *section {
	for i := range c.sections {
		if c.sections[i].name == name {
			return &c.sections[i]
		}
	}
	return nil
}

func (c *credentials) profile(name string) (Profile, bool) {
	s := c.section(name)
	if s == nil {
		return Profile{}, false
	}
	value := func(key string) string {
		i, ok := s.keys[key]
		if !ok {
			return ""
		}
		_, v, _ := strings.Cut(c.lines[i], "=")
		return strings.TrimSpace(v)
	}
	return Profile{
		Endpoint:        value(keyEndpoint),
		Bucket:          value(keyBucket),
		AccessKeyID:     value(keyAccessKeyID),
		SecretAccessKey: value(keySecretAccessKey),
	}, true
}

// with returns the file with the values of one profile written. A key without a value is left out.
func (c *credentials) with(name string, p Profile) (*credentials, error) {
	if err := CheckProfileName(name); err != nil {
		return nil, err
	}
	if err := p.checkValues(); err != nil {
		return nil, err
	}
	eol := "\n"
	if len(c.lines) > 0 && strings.HasSuffix(c.lines[0], "\r\n") {
		eol = "\r\n"
	}
	lines := slices.Clone(c.lines)
	if n := len(lines); n > 0 && !strings.HasSuffix(lines[n-1], "\n") {
		lines[n-1] += eol
	}

	s := c.section(name)
	if s == nil {
		if n := len(lines); n > 0 && !isBlank(lines[n-1]) {
			lines = append(lines, eol)
		}
		lines = append(lines, "["+name+"]"+eol)
		for _, f := range p.fields() {
			if f.value != "" {
				lines = append(lines, f.key+" = "+f.value+eol)
			}
		}
		return parseCredentials(strings.Join(lines, ""))
	}

	added := ""
	for _, f := range p.fields() {
		i, written := s.keys[f.key]
		switch {
		case written && f.value == "":
			lines[i] = ""
		case written:
			before, _, _ := strings.Cut(lines[i], "=")
			lines[i] = before + "= " + f.value + eol
		case f.value != "":
			added += f.key + " = " + f.value + eol
		}
	}
	lines[s.lastKey()] += added
	return parseCredentials(strings.Join(lines, ""))
}

// lastKey is the line of the last key, or the [name] line of a profile without keys.
func (s *section) lastKey() int {
	last := s.start
	for _, i := range s.keys {
		last = max(last, i)
	}
	return last
}

// without returns the file without one profile. Comments between its lines, or right below them, go
// with it. Comments above its [name], after a blank line, or right above the next [name] stay.
func (c *credentials) without(name string) (*credentials, error) {
	s := c.section(name)
	if s == nil {
		return c, nil
	}
	cut := s.lastKey() + 1
	below := cut
	for below < s.end && isComment(c.lines[below]) {
		below++
	}
	if below < s.end || s.end == len(c.lines) {
		cut = below
	}
	for cut < s.end && isBlank(c.lines[cut]) {
		cut++
	}
	start := s.start
	if cut == len(c.lines) {
		for start > 0 && isBlank(c.lines[start-1]) {
			start--
		}
	}
	return parseCredentials(strings.Join(slices.Concat(c.lines[:start], c.lines[cut:]), ""))
}
