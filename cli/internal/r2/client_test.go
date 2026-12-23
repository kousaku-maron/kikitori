package r2

import (
	"context"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func TestListAllObjectsPaginationAndUnescape(t *testing.T) {
	calls := 0
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if !strings.HasPrefix(r.Header.Get("Authorization"), "AWS4-HMAC-SHA256 ") {
			w.WriteHeader(http.StatusForbidden)
			return
		}
		if r.URL.Path != "/test-bucket" {
			t.Errorf("unexpected path: %s", r.URL.Path)
			w.WriteHeader(http.StatusNotFound)
			return
		}
		calls++
		w.Header().Set("Content-Type", "application/xml")
		if calls == 1 {
			_, _ = fmt.Fprint(w, `<ListBucketResult>
				<IsTruncated>true</IsTruncated>
				<NextContinuationToken>tok&amp;2</NextContinuationToken>
				<Contents><Key>meetings/a/meeting.json</Key><Size>120</Size></Contents>
			</ListBucketResult>`)
			return
		}
		if got := r.URL.Query().Get("continuation-token"); got != "tok&2" {
			t.Errorf("got continuation-token %q, want tok&2", got)
		}
		_, _ = fmt.Fprint(w, `<ListBucketResult>
			<IsTruncated>false</IsTruncated>
			<Contents><Key>meetings/b/transcript.json</Key><Size>450</Size></Contents>
		</ListBucketResult>`)
	}))
	defer srv.Close()

	client := NewClient(Config{
		Endpoint:        srv.URL,
		Bucket:          "test-bucket",
		AccessKeyID:     "ak",
		SecretAccessKey: "sk",
	})
	objs, err := client.ListAllObjects(context.Background(), "meetings/")
	if err != nil {
		t.Fatalf("ListAllObjects failed: %v", err)
	}
	if len(objs) != 2 || objs[0].Key != "meetings/a/meeting.json" || objs[1].Key != "meetings/b/transcript.json" {
		t.Fatalf("unexpected objects: %+v", objs)
	}
	if objs[0].Size != 120 || objs[1].Size != 450 {
		t.Fatalf("unexpected sizes: %+v", objs)
	}
}

func TestGetObject404AndUnauthorized(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/test-bucket/missing.json":
			w.WriteHeader(http.StatusNotFound)
		case "/test-bucket/denied.json":
			w.WriteHeader(http.StatusForbidden)
			_, _ = fmt.Fprint(w, `<Error><Code>AccessDenied</Code></Error>`)
		default:
			w.WriteHeader(http.StatusInternalServerError)
		}
	}))
	defer srv.Close()

	client := NewClient(Config{
		Endpoint:        srv.URL,
		Bucket:          "test-bucket",
		AccessKeyID:     "ak",
		SecretAccessKey: "sk",
	})

	_, err := client.GetObject(context.Background(), "missing.json")
	if !errors.Is(err, ErrNotFound) {
		t.Fatalf("expected ErrNotFound, got %v", err)
	}

	_, err = client.GetObject(context.Background(), "denied.json")
	if err == nil || !strings.Contains(err.Error(), "cannot read the bucket") {
		t.Fatalf("expected a refusal, got %v", err)
	}
}
