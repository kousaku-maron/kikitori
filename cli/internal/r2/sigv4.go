package r2

import (
	"crypto/hmac"
	"crypto/sha256"
	"encoding/hex"
	"net/http"
	"net/url"
	"sort"
	"strings"
	"time"
)

// Signer signs HTTP requests with AWS Signature Version 4 (AWS4-HMAC-SHA256)
// for Cloudflare R2's S3-compatible API (region="auto", service="s3").
type Signer struct {
	AccessKeyID     string
	SecretAccessKey string
	Region          string
	Service         string
}

// NewSigner creates a SigV4 signer configured for Cloudflare R2.
func NewSigner(accessKeyID, secretAccessKey string) Signer {
	return Signer{
		AccessKeyID:     accessKeyID,
		SecretAccessKey: secretAccessKey,
		Region:          "auto",
		Service:         "s3",
	}
}

// Sign computes and sets Host, x-amz-date, x-amz-content-sha256, and Authorization headers on req.
func (s Signer) Sign(req *http.Request, payload []byte, now time.Time) {
	region := s.Region
	if region == "" {
		region = "auto"
	}
	service := s.Service
	if service == "" {
		service = "s3"
	}

	utc := now.UTC()
	amzDate := utc.Format("20060102T150405Z")
	dateStamp := amzDate[:8]
	payloadHash := sha256Hex(payload)

	host := hostHeader(req.URL)
	req.Host = host
	req.Header.Set("x-amz-date", amzDate)
	req.Header.Set("x-amz-content-sha256", payloadHash)

	canonicalHeaders, signedHeaders := buildCanonicalHeaders(req.Header, host)
	canonicalURI := buildCanonicalURI(req.URL)
	canonicalQuery := buildCanonicalQuery(req.URL)

	canonicalRequest := strings.Join([]string{
		strings.ToUpper(req.Method),
		canonicalURI,
		canonicalQuery,
		canonicalHeaders,
		signedHeaders,
		payloadHash,
	}, "\n")

	credentialScope := dateStamp + "/" + region + "/" + service + "/aws4_request"
	stringToSign := strings.Join([]string{
		"AWS4-HMAC-SHA256",
		amzDate,
		credentialScope,
		sha256Hex([]byte(canonicalRequest)),
	}, "\n")

	signingKey := deriveSigningKey(s.SecretAccessKey, dateStamp, region, service)
	signature := hex.EncodeToString(hmacSHA256(signingKey, []byte(stringToSign)))

	authHeader := "AWS4-HMAC-SHA256 Credential=" + s.AccessKeyID + "/" + credentialScope +
		", SignedHeaders=" + signedHeaders +
		", Signature=" + signature
	req.Header.Set("Authorization", authHeader)
}

func deriveSigningKey(secretKey, dateStamp, region, service string) []byte {
	kDate := hmacSHA256([]byte("AWS4"+secretKey), []byte(dateStamp))
	kRegion := hmacSHA256(kDate, []byte(region))
	kService := hmacSHA256(kRegion, []byte(service))
	return hmacSHA256(kService, []byte("aws4_request"))
}

func sha256Hex(data []byte) string {
	sum := sha256.Sum256(data)
	return hex.EncodeToString(sum[:])
}

func hmacSHA256(key, msg []byte) []byte {
	mac := hmac.New(sha256.New, key)
	_, _ = mac.Write(msg)
	return mac.Sum(nil)
}

func hostHeader(u *url.URL) string {
	hostname := u.Hostname()
	port := u.Port()
	if port == "" {
		return hostname
	}
	scheme := strings.ToLower(u.Scheme)
	if (scheme == "https" && port == "443") || (scheme == "http" && port == "80") {
		return hostname
	}
	return hostname + ":" + port
}

type headerPair struct {
	key   string
	value string
}

func buildCanonicalHeaders(h http.Header, host string) (canonical, signed string) {
	merged := make(map[string]string, len(h)+1)
	merged["host"] = trimHeaderValue(host)
	for k, vals := range h {
		lk := strings.ToLower(k)
		if lk == "authorization" || lk == "host" {
			continue
		}
		cleaned := make([]string, len(vals))
		for i, v := range vals {
			cleaned[i] = trimHeaderValue(v)
		}
		merged[lk] = strings.Join(cleaned, ",")
	}
	pairs := make([]headerPair, 0, len(merged))
	for k, v := range merged {
		pairs = append(pairs, headerPair{key: k, value: v})
	}
	sort.Slice(pairs, func(i, j int) bool { return pairs[i].key < pairs[j].key })

	var cb strings.Builder
	names := make([]string, len(pairs))
	for i, p := range pairs {
		cb.WriteString(p.key)
		cb.WriteByte(':')
		cb.WriteString(p.value)
		cb.WriteByte('\n')
		names[i] = p.key
	}
	return cb.String(), strings.Join(names, ";")
}

func buildCanonicalURI(u *url.URL) string {
	rawPath := u.Path
	if rawPath == "" {
		return "/"
	}
	segments := strings.Split(rawPath, "/")
	for i, seg := range segments {
		segments[i] = URIEncode(seg)
	}
	joined := strings.Join(segments, "/")
	if !strings.HasPrefix(joined, "/") {
		joined = "/" + joined
	}
	return joined
}

func buildCanonicalQuery(u *url.URL) string {
	if u.RawQuery == "" {
		return ""
	}
	values, err := url.ParseQuery(u.RawQuery)
	if err != nil || len(values) == 0 {
		return ""
	}
	type kv struct{ k, v string }
	var pairs []kv
	for k, vs := range values {
		ek := URIEncode(k)
		for _, v := range vs {
			pairs = append(pairs, kv{k: ek, v: URIEncode(v)})
		}
	}
	sort.Slice(pairs, func(i, j int) bool {
		if pairs[i].k == pairs[j].k {
			return pairs[i].v < pairs[j].v
		}
		return pairs[i].k < pairs[j].k
	})
	var sb strings.Builder
	for i, p := range pairs {
		if i > 0 {
			sb.WriteByte('&')
		}
		sb.WriteString(p.k)
		sb.WriteByte('=')
		sb.WriteString(p.v)
	}
	return sb.String()
}

// URIEncode performs AWS SigV4 percent-encoding (unreserved: A-Z a-z 0-9 - _ . ~).
func URIEncode(s string) string {
	const hexDigits = "0123456789ABCDEF"
	var sb strings.Builder
	sb.Grow(len(s))
	for i := 0; i < len(s); i++ {
		b := s[i]
		isUnreserved := (b >= 'A' && b <= 'Z') ||
			(b >= 'a' && b <= 'z') ||
			(b >= '0' && b <= '9') ||
			b == '-' || b == '_' || b == '.' || b == '~'
		if isUnreserved {
			sb.WriteByte(b)
		} else {
			sb.WriteByte('%')
			sb.WriteByte(hexDigits[b>>4])
			sb.WriteByte(hexDigits[b&0x0F])
		}
	}
	return sb.String()
}

func trimHeaderValue(v string) string {
	v = strings.TrimSpace(v)
	var sb strings.Builder
	sb.Grow(len(v))
	lastSpace := false
	for i := 0; i < len(v); i++ {
		c := v[i]
		if c == ' ' || c == '\t' {
			if !lastSpace {
				sb.WriteByte(' ')
				lastSpace = true
			}
		} else {
			sb.WriteByte(c)
			lastSpace = false
		}
	}
	return sb.String()
}
