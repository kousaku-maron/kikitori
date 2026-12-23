package auth

import "testing"

func TestParseEndpointURL(t *testing.T) {
	tests := []struct {
		name    string
		input   string
		want    ParsedEndpoint
		wantErr bool
	}{
		{
			name:  "bucket-scoped default R2 URL",
			input: "https://0123456789abcdef0123456789abcdef.r2.cloudflarestorage.com/kikitori-meetings",
			want: ParsedEndpoint{
				BaseEndpoint: "https://0123456789abcdef0123456789abcdef.r2.cloudflarestorage.com",
				AccountID:    "0123456789abcdef0123456789abcdef",
				Jurisdiction: "default",
				Bucket:       "kikitori-meetings",
			},
		},
		{
			name:  "bucket-scoped URL with trailing slash",
			input: "  https://acct-1.eu.r2.cloudflarestorage.com/my-bucket/  ",
			want: ParsedEndpoint{
				BaseEndpoint: "https://acct-1.eu.r2.cloudflarestorage.com",
				AccountID:    "acct-1",
				Jurisdiction: "eu",
				Bucket:       "my-bucket",
			},
		},
		{
			name:  "bucketless US R2 URL",
			input: "https://acct-2.us.r2.cloudflarestorage.com",
			want: ParsedEndpoint{
				BaseEndpoint: "https://acct-2.us.r2.cloudflarestorage.com",
				AccountID:    "acct-2",
				Jurisdiction: "us",
				Bucket:       "",
			},
		},
		{
			name:  "fedramp R2 URL",
			input: "https://acct-3.fedramp.r2.cloudflarestorage.com/logs",
			want: ParsedEndpoint{
				BaseEndpoint: "https://acct-3.fedramp.r2.cloudflarestorage.com",
				AccountID:    "acct-3",
				Jurisdiction: "fedramp",
				Bucket:       "logs",
			},
		},
		{
			name:  "custom local endpoint with bucket",
			input: "http://127.0.0.1:9000/test-bucket",
			want: ParsedEndpoint{
				BaseEndpoint: "http://127.0.0.1:9000",
				Bucket:       "test-bucket",
			},
		},
		{
			name:    "empty",
			input:   "   ",
			wantErr: true,
		},
		{
			name:    "invalid scheme",
			input:   "ftp://acct.r2.cloudflarestorage.com/bucket",
			wantErr: true,
		},
		{
			name:    "nested path rejected",
			input:   "https://acct.r2.cloudflarestorage.com/bucket/prefix",
			wantErr: true,
		},
		{
			name:    "comment after the bucket rejected",
			input:   "https://acct.r2.cloudflarestorage.com/bucket # mine",
			wantErr: true,
		},
		{
			name:    "query rejected",
			input:   "https://acct.r2.cloudflarestorage.com/bucket?x=1",
			wantErr: true,
		},
		{
			name:    "userinfo rejected",
			input:   "https://user:pass@acct.r2.cloudflarestorage.com/bucket",
			wantErr: true,
		},
	}

	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			got, err := ParseEndpointURL(tc.input)
			if tc.wantErr {
				if err == nil {
					t.Fatalf("expected error for %q, got %+v", tc.input, got)
				}
				return
			}
			if err != nil {
				t.Fatalf("unexpected error for %q: %v", tc.input, err)
			}
			if got != tc.want {
				t.Fatalf("got %+v, want %+v", got, tc.want)
			}
		})
	}
}
