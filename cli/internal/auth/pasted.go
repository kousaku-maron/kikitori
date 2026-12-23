package auth

import (
	"net/url"
	"strings"
	"unicode"
)

// Field is one of the values that connect a bucket. The labels are the words of Cloudflare.
type Field string

const (
	FieldAccessKeyID     Field = "Access Key ID"
	FieldSecretAccessKey Field = "Secret Access Key"
	FieldEndpoint        Field = "S3 Endpoint URL"
	FieldBucket          Field = "Bucket"
)

// EndpointExample is the form of an S3 Endpoint URL.
const EndpointExample = "https://<ACCOUNT_ID>.r2.cloudflarestorage.com/<BUCKET>"

// Mistake is what is surely wrong with a pasted value. The app has the same ones in R2KeyDraft.swift,
// and the tests of both read testdata/r2-key-rules.json.
type Mistake string

const (
	NoMistake    Mistake = ""
	TokenValue   Mistake = "tokenValue"
	SecretAsID   Mistake = "secretAsID"
	IDAsSecret   Mistake = "idAsSecret"
	BrokenValue  Mistake = "broken"
	NotAnS3URL   Mistake = "notEndpoint"
	accessKeyLen         = 32 // the ID of the token
	secretKeyLen         = 64 // a SHA-256
)

// FindMistake finds only what is wrong for sure; about the rest R2 is asked. endpoint is empty while
// it is not known. The forms are those of
// https://developers.cloudflare.com/fundamentals/api/get-started/token-formats/ and
// https://developers.cloudflare.com/r2/api/tokens/.
func FindMistake(field Field, value, endpoint string) Mistake {
	value = strings.TrimSpace(value)
	if value == "" {
		return NoMistake
	}
	if field == FieldEndpoint {
		return endpointMistake(value)
	}
	if strings.ContainsFunc(value, unicode.IsSpace) {
		return BrokenValue
	}
	if field == FieldBucket {
		return NoMistake
	}
	if strings.HasPrefix(value, "cfut_") || strings.HasPrefix(value, "cfat_") {
		return TokenValue
	}
	// Another server that speaks S3 has keys of its own form.
	if endpointMistake(endpoint) == NoMistake {
		if parsed, err := ParseEndpointURL(endpoint); err == nil && parsed.AccountID == "" {
			return NoMistake
		}
	}
	switch {
	case field == FieldAccessKeyID && isHex(value, secretKeyLen):
		return SecretAsID
	case field == FieldSecretAccessKey && isHex(value, accessKeyLen):
		return IDAsSecret
	}
	return NoMistake
}

func endpointMistake(value string) Mistake {
	value = strings.TrimSpace(value)
	if value == "" {
		return NoMistake
	}
	if _, err := ParseEndpointURL(value); err != nil {
		return NotAnS3URL
	}
	// The page itself, and the address at which a bucket is public.
	if u, err := url.Parse(value); err == nil {
		host := strings.ToLower(u.Hostname())
		if host == "dash.cloudflare.com" || strings.HasSuffix(host, ".r2.dev") {
			return NotAnS3URL
		}
	}
	return NoMistake
}

func isHex(text string, length int) bool {
	return len(text) == length && strings.Trim(text, "0123456789abcdefABCDEF") == ""
}

// Text says what to do, and never quotes the value.
func (m Mistake) Text(field Field) string {
	switch m {
	case TokenValue:
		return "That is the Token value. Paste the " + string(field) + "."
	case SecretAsID:
		return "That is the Secret Access Key. Paste the Access Key ID."
	case IDAsSecret:
		return "That is the Access Key ID. Paste the Secret Access Key."
	case BrokenValue:
		return "There is a space or a line break in the middle of the " + string(field) + ". Paste it again."
	case NotAnS3URL:
		return "That is not an S3 Endpoint URL. It looks like " + EndpointExample
	}
	return ""
}
