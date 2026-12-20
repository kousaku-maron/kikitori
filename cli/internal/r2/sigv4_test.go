package r2

import (
	"net/http"
	"net/url"
	"strings"
	"testing"
	"time"
)

func TestSigV4SignDeterministic(t *testing.T) {
	signer := NewSigner("test-access-key", "test-secret-key")
	fixedTime := time.Date(2026, 12, 20, 12, 0, 0, 0, time.UTC)
	payload := []byte(`{"id":"20261220-120000"}`)

	u, err := url.Parse("https://acct-1.r2.cloudflarestorage.com/my-bucket/meetings/20261220-120000/meeting.json")
	if err != nil {
		t.Fatal(err)
	}
	req, err := http.NewRequest(http.MethodPut, u.String(), nil)
	if err != nil {
		t.Fatal(err)
	}
	req.Header.Set("Content-Type", "application/json; charset=utf-8")
	signer.Sign(req, payload, fixedTime)

	if req.Host != "acct-1.r2.cloudflarestorage.com" {
		t.Fatalf("got Host %q", req.Host)
	}
	if req.Header.Get("x-amz-date") != "20261220T120000Z" {
		t.Fatalf("got x-amz-date %q", req.Header.Get("x-amz-date"))
	}
	payloadHash := sha256Hex(payload)
	if req.Header.Get("x-amz-content-sha256") != payloadHash {
		t.Fatalf("got x-amz-content-sha256 %q, want %q", req.Header.Get("x-amz-content-sha256"), payloadHash)
	}

	canonicalRequest := strings.Join([]string{
		"PUT",
		"/my-bucket/meetings/20261220-120000/meeting.json",
		"",
		"content-type:application/json; charset=utf-8",
		"host:acct-1.r2.cloudflarestorage.com",
		"x-amz-content-sha256:" + payloadHash,
		"x-amz-date:20261220T120000Z",
		"",
		"content-type;host;x-amz-content-sha256;x-amz-date",
		payloadHash,
	}, "\n")
	stringToSign := strings.Join([]string{
		"AWS4-HMAC-SHA256",
		"20261220T120000Z",
		"20261220/auto/s3/aws4_request",
		sha256Hex([]byte(canonicalRequest)),
	}, "\n")
	key := deriveSigningKey("test-secret-key", "20261220", "auto", "s3")
	expectedSig := strings.ToLower(string(hexEncode(hmacSHA256(key, []byte(stringToSign)))))

	auth := req.Header.Get("Authorization")
	if !strings.HasPrefix(auth, "AWS4-HMAC-SHA256 Credential=test-access-key/20261220/auto/s3/aws4_request, ") {
		t.Fatalf("unexpected Authorization prefix: %s", auth)
	}
	if !strings.Contains(auth, "SignedHeaders=content-type;host;x-amz-content-sha256;x-amz-date, ") {
		t.Fatalf("unexpected SignedHeaders: %s", auth)
	}
	if !strings.HasSuffix(auth, "Signature="+expectedSig) {
		t.Fatalf("got Authorization %s, want suffix Signature=%s", auth, expectedSig)
	}
}

func hexEncode(b []byte) []byte {
	const digits = "0123456789abcdef"
	out := make([]byte, len(b)*2)
	for i, v := range b {
		out[i*2] = digits[v>>4]
		out[i*2+1] = digits[v&0x0f]
	}
	return out
}

func TestCanonicalQueryStringSortedAndEncoded(t *testing.T) {
	u, err := url.Parse("https://acct.r2.cloudflarestorage.com/bucket?prefix=meetings%2F&max-keys=1&list-type=2")
	if err != nil {
		t.Fatal(err)
	}
	got := buildCanonicalQuery(u)
	want := "list-type=2&max-keys=1&prefix=meetings%2F"
	if got != want {
		t.Fatalf("got %q, want %q", got, want)
	}
}

func TestURIEncodeUnicodeAndSpaces(t *testing.T) {
	if got := URIEncode("a b-c_d.e~f/g"); got != "a%20b-c_d.e~f%2Fg" {
		t.Fatalf("got %q", got)
	}
	if got := URIEncode("会議"); got != "%E4%BC%9A%E8%AD%B0" {
		t.Fatalf("got %q", got)
	}
}

func TestParseDateFilter(t *testing.T) {
	start, err := ParseDateFilter("2026-12-18", false)
	if err != nil {
		t.Fatal(err)
	}
	if got := start.UTC().Format(time.RFC3339); got != "2026-12-18T00:00:00Z" {
		t.Fatalf("got %q", got)
	}
	end, err := ParseDateFilter("2026-12-18", true)
	if err != nil {
		t.Fatal(err)
	}
	if end.UTC().Year() != 2026 || end.UTC().Month() != 12 || end.UTC().Day() != 18 || end.UTC().Hour() != 23 || end.UTC().Minute() != 59 {
		t.Fatalf("unexpected end of day: %v", end)
	}
}

func TestResolveRangeFilter(t *testing.T) {
	// Wednesday 2026-12-23 15:00 UTC -> Monday is 2026-12-21
	now := time.Date(2026, 12, 23, 15, 0, 0, 0, time.UTC)

	since, until, err := ResolveRangeFilter("this-week", now)
	if err != nil {
		t.Fatal(err)
	}
	if since.Format(time.RFC3339) != "2026-12-21T00:00:00Z" || until.Format(time.RFC3339) != "2026-12-27T23:59:59Z" {
		t.Fatalf("this-week: got %s .. %s", since.Format(time.RFC3339), until.Format(time.RFC3339))
	}

	since, until, err = ResolveRangeFilter("last-week", now)
	if err != nil {
		t.Fatal(err)
	}
	if since.Format(time.RFC3339) != "2026-12-14T00:00:00Z" || until.Format(time.RFC3339) != "2026-12-20T23:59:59Z" {
		t.Fatalf("last-week: got %s .. %s", since.Format(time.RFC3339), until.Format(time.RFC3339))
	}

	since, until, err = ResolveRangeFilter("last-30-days", now)
	if err != nil {
		t.Fatal(err)
	}
	if since.Format(time.RFC3339) != "2026-11-23T00:00:00Z" || until.Format(time.RFC3339) != "2026-12-23T23:59:59Z" {
		t.Fatalf("last-30-days: got %s .. %s", since.Format(time.RFC3339), until.Format(time.RFC3339))
	}

	if _, _, err := ResolveRangeFilter("bogus", now); err == nil {
		t.Fatalf("expected error for unknown range")
	}
}
