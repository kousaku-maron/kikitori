package auth

import (
	"errors"
	"net/url"
	"strings"
)

// ParsedEndpoint holds the normalized S3 endpoint components extracted from a
// bucket-scoped or bucketless Cloudflare R2 endpoint URL.
type ParsedEndpoint struct {
	BaseEndpoint string // scheme://host[:port], no trailing slash or bucket path
	AccountID    string
	Jurisdiction string // "", "eu", "us", "fedramp"
	Bucket       string
}

var errEndpointEnd = errors.New("the endpoint URL must end with the bucket name, like https://<ACCOUNT_ID>.r2.cloudflarestorage.com/<BUCKET>")

// ParseEndpointURL parses an S3 Endpoint URL such as:
//   - https://<ACCOUNT_ID>.r2.cloudflarestorage.com/<bucket>
//   - https://<ACCOUNT_ID>.eu.r2.cloudflarestorage.com/<bucket>
//   - https://<ACCOUNT_ID>.r2.cloudflarestorage.com
//   - http://127.0.0.1:8080/<bucket> (custom / local test endpoint)
//
// Its errors never quote raw, which can be a key pasted into the wrong place.
func ParseEndpointURL(raw string) (ParsedEndpoint, error) {
	trimmed := strings.TrimSpace(raw)
	if trimmed == "" {
		return ParsedEndpoint{}, errors.New("the endpoint URL is empty")
	}
	u, err := url.Parse(trimmed)
	if err != nil || strings.ContainsAny(trimmed, "<>") {
		return ParsedEndpoint{}, errors.New("the endpoint URL is not valid")
	}
	scheme := strings.ToLower(u.Scheme)
	if (scheme != "https" && scheme != "http") || u.Host == "" {
		return ParsedEndpoint{}, errors.New("the endpoint URL must start with https:// or http://")
	}
	if u.User != nil {
		return ParsedEndpoint{}, errors.New("the endpoint URL must not have a user name or a password")
	}

	if u.RawQuery != "" || u.Fragment != "" || strings.ContainsAny(u.Path, " \t") {
		return ParsedEndpoint{}, errEndpointEnd
	}

	parsed := ParsedEndpoint{
		BaseEndpoint: scheme + "://" + u.Host,
	}

	accountID, jurisdiction := extractR2AccountAndJurisdiction(u.Hostname())
	parsed.AccountID = accountID
	parsed.Jurisdiction = jurisdiction

	path := strings.Trim(u.Path, "/")
	if path != "" {
		segments := strings.Split(path, "/")
		if len(segments) > 1 {
			return ParsedEndpoint{}, errEndpointEnd
		}
		parsed.Bucket = segments[0]
	}

	return parsed, nil
}

// DefaultR2Endpoint returns the canonical Cloudflare R2 S3 endpoint URL for an
// account ID and optional jurisdiction ("default", "", "eu", "us", "fedramp").
func DefaultR2Endpoint(accountID, jurisdiction string) (string, error) {
	acct := strings.TrimSpace(accountID)
	if acct == "" {
		return "", errors.New("an account ID or an endpoint URL is needed")
	}
	switch strings.ToLower(strings.TrimSpace(jurisdiction)) {
	case "", "default":
		return "https://" + acct + ".r2.cloudflarestorage.com", nil
	case "eu":
		return "https://" + acct + ".eu.r2.cloudflarestorage.com", nil
	case "us":
		return "https://" + acct + ".us.r2.cloudflarestorage.com", nil
	case "fedramp":
		return "https://" + acct + ".fedramp.r2.cloudflarestorage.com", nil
	default:
		return "", errors.New("the jurisdiction must be default, eu, us, or fedramp")
	}
}

func extractR2AccountAndJurisdiction(hostname string) (accountID, jurisdiction string) {
	const suffix = ".r2.cloudflarestorage.com"
	lower := strings.ToLower(hostname)
	if !strings.HasSuffix(lower, suffix) {
		return "", ""
	}
	prefix := hostname[:len(hostname)-len(suffix)]
	if prefix == "" {
		return "", ""
	}
	parts := strings.Split(prefix, ".")
	if len(parts) == 1 {
		return parts[0], "default"
	}
	if len(parts) == 2 {
		switch strings.ToLower(parts[1]) {
		case "eu", "us", "fedramp":
			return parts[0], strings.ToLower(parts[1])
		}
	}
	return "", ""
}
