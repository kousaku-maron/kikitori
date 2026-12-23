package r2

import (
	"context"
	"encoding/xml"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"time"
)

// ErrNotFound is returned when an S3 object does not exist (HTTP 404).
var ErrNotFound = errors.New("object not found")

// Config holds the S3-compatible connection settings for a single R2 bucket.
type Config struct {
	Endpoint        string // base URL without bucket path, e.g. https://<ACCOUNT_ID>.r2.cloudflarestorage.com
	Bucket          string
	AccessKeyID     string
	SecretAccessKey string
}

// ObjectSummary represents one object returned by S3 ListObjectsV2.
type ObjectSummary struct {
	Key          string
	Size         int64
	LastModified string
}

// ListObjectsResult holds a single page of S3 ListObjectsV2 output.
type ListObjectsResult struct {
	Objects               []ObjectSummary
	IsTruncated           bool
	NextContinuationToken string
}

// Client is a read-only Cloudflare R2 S3-compatible HTTP client signed with SigV4.
type Client struct {
	HTTPClient *http.Client
	Config     Config
	Now        func() time.Time
}

// NewClient creates a read-only R2 client with a sensible HTTP timeout.
func NewClient(cfg Config) *Client {
	return &Client{
		HTTPClient: &http.Client{Timeout: 30 * time.Second},
		Config:     cfg,
		Now:        time.Now,
	}
}

func (c *Client) now() time.Time {
	if c.Now != nil {
		return c.Now()
	}
	return time.Now()
}

func (c *Client) httpClient() *http.Client {
	if c.HTTPClient != nil {
		return c.HTTPClient
	}
	return http.DefaultClient
}

// Verify checks read access to the configured bucket via ListObjectsV2 (max-keys=1).
func (c *Client) Verify(ctx context.Context) error {
	_, err := c.ListObjectsV2(ctx, "", 1, "")
	return err
}

// GetObject fetches an object by key. Returns (nil, ErrNotFound) on HTTP 404.
func (c *Client) GetObject(ctx context.Context, key string) ([]byte, error) {
	u, err := c.objectURL(key)
	if err != nil {
		return nil, err
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, u.String(), nil)
	if err != nil {
		return nil, err
	}
	// Preserve exact URL fields for canonical signing.
	req.URL = u
	NewSigner(c.Config.AccessKeyID, c.Config.SecretAccessKey).Sign(req, nil, c.now())

	resp, err := c.httpClient().Do(req)
	if err != nil {
		return nil, fmt.Errorf("cannot reach R2: %w", err)
	}
	defer func() { _ = resp.Body.Close() }()

	body, err := io.ReadAll(resp.Body)
	if err != nil {
		return nil, fmt.Errorf("cannot read the answer of R2: %w", err)
	}
	if resp.StatusCode == http.StatusNotFound {
		return nil, ErrNotFound
	}
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return nil, c.s3Error(resp.StatusCode, body, key)
	}
	return body, nil
}

// ListObjectsV2 calls S3 ListObjectsV2 on the configured bucket.
func (c *Client) ListObjectsV2(ctx context.Context, prefix string, maxKeys int, continuationToken string) (ListObjectsResult, error) {
	u, err := c.bucketURL()
	if err != nil {
		return ListObjectsResult{}, err
	}
	q := url.Values{}
	q.Set("list-type", "2")
	if prefix != "" {
		q.Set("prefix", prefix)
	}
	if maxKeys > 0 {
		q.Set("max-keys", strconv.Itoa(maxKeys))
	}
	if continuationToken != "" {
		q.Set("continuation-token", continuationToken)
	}
	u.RawQuery = q.Encode()

	req, err := http.NewRequestWithContext(ctx, http.MethodGet, u.String(), nil)
	if err != nil {
		return ListObjectsResult{}, err
	}
	req.URL = u
	NewSigner(c.Config.AccessKeyID, c.Config.SecretAccessKey).Sign(req, nil, c.now())

	resp, err := c.httpClient().Do(req)
	if err != nil {
		return ListObjectsResult{}, fmt.Errorf("cannot reach R2: %w", err)
	}
	defer func() { _ = resp.Body.Close() }()

	body, err := io.ReadAll(resp.Body)
	if err != nil {
		return ListObjectsResult{}, fmt.Errorf("cannot read the answer of R2: %w", err)
	}
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return ListObjectsResult{}, c.s3Error(resp.StatusCode, body, "")
	}
	return parseListObjectsV2XML(body)
}

// ListAllObjects lists every object matching prefix, following continuation tokens.
func (c *Client) ListAllObjects(ctx context.Context, prefix string) ([]ObjectSummary, error) {
	var collected []ObjectSummary
	token := ""
	for {
		page, err := c.ListObjectsV2(ctx, prefix, 0, token)
		if err != nil {
			return nil, err
		}
		collected = append(collected, page.Objects...)
		if !page.IsTruncated || page.NextContinuationToken == "" {
			break
		}
		token = page.NextContinuationToken
	}
	return collected, nil
}

func (c *Client) bucketURL() (*url.URL, error) {
	if strings.TrimSpace(c.Config.Bucket) == "" {
		return nil, fmt.Errorf("the bucket name is not set")
	}
	base, err := url.Parse(strings.TrimSpace(c.Config.Endpoint))
	if err != nil || (base.Scheme != "http" && base.Scheme != "https") || base.Host == "" {
		return nil, fmt.Errorf("the endpoint URL is not valid")
	}
	base.Path = "/" + c.Config.Bucket
	base.RawPath = "/" + URIEncode(c.Config.Bucket)
	base.RawQuery = ""
	base.Fragment = ""
	return base, nil
}

func (c *Client) objectURL(key string) (*url.URL, error) {
	if strings.TrimSpace(c.Config.Bucket) == "" {
		return nil, fmt.Errorf("the bucket name is not set")
	}
	base, err := url.Parse(strings.TrimSpace(c.Config.Endpoint))
	if err != nil || (base.Scheme != "http" && base.Scheme != "https") || base.Host == "" {
		return nil, fmt.Errorf("the endpoint URL is not valid")
	}
	trimmedKey := strings.Trim(key, "/")
	keySegments := strings.Split(trimmedKey, "/")
	encodedSegments := make([]string, len(keySegments))
	for i, seg := range keySegments {
		encodedSegments[i] = URIEncode(seg)
	}
	base.Path = "/" + c.Config.Bucket + "/" + trimmedKey
	base.RawPath = "/" + URIEncode(c.Config.Bucket) + "/" + strings.Join(encodedSegments, "/")
	base.RawQuery = ""
	base.Fragment = ""
	return base, nil
}

type listBucketResultXML struct {
	IsTruncated           bool   `xml:"IsTruncated"`
	NextContinuationToken string `xml:"NextContinuationToken"`
	Contents              []struct {
		Key          string `xml:"Key"`
		Size         int64  `xml:"Size"`
		LastModified string `xml:"LastModified"`
	} `xml:"Contents"`
}

func parseListObjectsV2XML(data []byte) (ListObjectsResult, error) {
	var parsed listBucketResultXML
	if err := xml.Unmarshal(data, &parsed); err != nil {
		return ListObjectsResult{}, fmt.Errorf("cannot read the file list of R2: %w", err)
	}
	objects := make([]ObjectSummary, len(parsed.Contents))
	for i, item := range parsed.Contents {
		objects[i] = ObjectSummary{
			Key:          item.Key,
			Size:         item.Size,
			LastModified: item.LastModified,
		}
	}
	return ListObjectsResult{
		Objects:               objects,
		IsTruncated:           parsed.IsTruncated,
		NextContinuationToken: parsed.NextContinuationToken,
	}, nil
}

type s3ErrorXML struct {
	Code string `xml:"Code"`
}

func (c *Client) s3Error(status int, body []byte, key string) error {
	var parsed s3ErrorXML
	_ = xml.Unmarshal(body, &parsed)
	if status == http.StatusUnauthorized || status == http.StatusForbidden {
		return fmt.Errorf("R2 refused access to the bucket %q (HTTP %d). Check the Access Key ID, the Secret Access Key, and that the token may read this bucket", c.Config.Bucket, status)
	}
	if status == http.StatusNotFound && key != "" {
		return fmt.Errorf("%s is not in R2", key)
	}
	if parsed.Code == "NoSuchBucket" {
		return fmt.Errorf("there is no bucket %q in this account. Check the end of the endpoint URL", c.Config.Bucket)
	}
	if parsed.Code != "" {
		return fmt.Errorf("R2 answered with an error (HTTP %d, %s)", status, parsed.Code)
	}
	return fmt.Errorf("R2 answered with an error (HTTP %d)", status)
}
