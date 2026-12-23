package auth

import (
	"errors"
	"fmt"
	"strings"
)

// DefaultProfile is the profile that is used when nothing names another one.
const DefaultProfile = "default"

// Profile is one R2 bucket and the key that reads it, as the credentials file writes it.
type Profile struct {
	Endpoint        string // with the bucket, as R2 shows it
	Bucket          string // only for an endpoint without a bucket
	AccessKeyID     string
	SecretAccessKey string
}

// Connection is what the R2 client needs.
type Connection struct {
	Endpoint        string // without the bucket
	AccountID       string // empty when the endpoint is not one of R2
	Bucket          string
	AccessKeyID     string
	SecretAccessKey string
}

// CheckProfileName reports whether name can be written as [name].
func CheckProfileName(name string) error {
	if name == "" {
		return errors.New("the profile name is empty")
	}
	for _, r := range name {
		letterOrDigit := r >= 'a' && r <= 'z' || r >= 'A' && r <= 'Z' || r >= '0' && r <= '9'
		if !letterOrDigit && !strings.ContainsRune("-_.", r) {
			return errors.New("a profile name can have only letters, digits, `-`, `_`, and `.`")
		}
	}
	return nil
}

// connect reads the account and the bucket from the endpoint. missing holds the keys of the
// credentials file that the profile lacks.
func (p Profile) connect() (conn Connection, missing []string, err error) {
	conn = Connection{Bucket: p.Bucket, AccessKeyID: p.AccessKeyID, SecretAccessKey: p.SecretAccessKey}
	if p.Endpoint == "" {
		missing = append(missing, keyEndpoint)
	} else {
		parsed, err := ParseEndpointURL(p.Endpoint)
		if err != nil {
			return conn, nil, err
		}
		if parsed.Bucket != "" && p.Bucket != "" {
			return conn, nil, errors.New("`endpoint` already ends with the bucket. Delete the `bucket` line")
		}
		conn.Endpoint, conn.AccountID = parsed.BaseEndpoint, parsed.AccountID
		if parsed.Bucket != "" {
			conn.Bucket = parsed.Bucket
		}
		if conn.Bucket == "" {
			missing = append(missing, "the bucket at the end of "+keyEndpoint)
		}
	}
	if p.AccessKeyID == "" {
		missing = append(missing, keyAccessKeyID)
	}
	if p.SecretAccessKey == "" {
		missing = append(missing, keySecretAccessKey)
	}
	return conn, missing, nil
}

// Same reports whether both profiles connect to the same bucket with the same key.
func (p Profile) Same(other Profile) bool {
	a, _, errA := p.connect()
	b, _, errB := other.connect()
	return errA == nil && errB == nil && a == b
}

// NewProfile makes the profile of a connection, with the bucket in the endpoint.
func NewProfile(conn Connection) (Profile, error) {
	endpoint := conn.Endpoint + "/" + conn.Bucket
	if parsed, err := ParseEndpointURL(endpoint); err != nil || parsed.Bucket != conn.Bucket {
		return Profile{}, errors.New("that is not a bucket name. Copy the name that R2 shows")
	}
	p := Profile{Endpoint: endpoint, AccessKeyID: conn.AccessKeyID, SecretAccessKey: conn.SecretAccessKey}
	return p, p.checkValues()
}

// checkValues refuses a value that would not stay on its own line of the file.
func (p Profile) checkValues() error {
	for _, field := range p.fields() {
		if strings.ContainsFunc(field.value, func(r rune) bool { return r < ' ' || r == 0x7f }) {
			return fmt.Errorf("%s must be one line, without control characters", field.key)
		}
	}
	return nil
}

// MaskKey masks an Access Key ID for display without revealing the full value.
func MaskKey(key string) string {
	k := strings.TrimSpace(key)
	if k == "" {
		return ""
	}
	if len(k) <= 8 {
		return "****"
	}
	return k[:4] + "..." + k[len(k)-4:]
}
