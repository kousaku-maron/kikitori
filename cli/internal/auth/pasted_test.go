package auth

import (
	"encoding/json"
	"os"
	"strings"
	"testing"
)

// The app reads the same examples, so that both say the same about the same value.
func TestPastedValuesAsTheAppSeesThem(t *testing.T) {
	data, err := os.ReadFile("testdata/r2-key-rules.json")
	if err != nil {
		t.Fatal(err)
	}
	var rules struct {
		Pasted []struct {
			Name, AccessKeyID, SecretAccessKey, Endpoint, Bucket string
			AsksForBucket                                        bool
			Mistakes                                             map[string]Mistake
		}
	}
	if err := json.Unmarshal(data, &rules); err != nil || len(rules.Pasted) < 20 {
		t.Fatalf("%d examples, %v", len(rules.Pasted), err)
	}
	fill := strings.NewReplacer("{hex32}", strings.Repeat("0a", 16), "{hex64}", strings.Repeat("0B", 32),
		"{cfut}", "cfut_"+strings.Repeat("x", 48), "{cfat}", "cfat_"+strings.Repeat("x", 48))
	for _, ex := range rules.Pasted {
		endpoint := fill.Replace(ex.Endpoint)
		for _, f := range []struct {
			name  string
			field Field
			value string
		}{
			{"accessKeyId", FieldAccessKeyID, ex.AccessKeyID},
			{"secretAccessKey", FieldSecretAccessKey, ex.SecretAccessKey},
			{"endpoint", FieldEndpoint, ex.Endpoint},
			{"bucket", FieldBucket, ex.Bucket},
		} {
			value := fill.Replace(f.value)
			got := FindMistake(f.field, value, endpoint)
			if got != ex.Mistakes[f.name] {
				t.Errorf("%s: %s: got %q, want %q", ex.Name, f.name, got, ex.Mistakes[f.name])
			}
			if text := got.Text(f.field); (got == NoMistake) != (text == "") || got != NoMistake && strings.Contains(text, strings.TrimSpace(value)) {
				t.Errorf("%s: %s: %q", ex.Name, f.name, text)
			}
		}
		parsed, err := ParseEndpointURL(endpoint)
		asks := err == nil && FindMistake(FieldEndpoint, endpoint, "") == NoMistake && parsed.Bucket == ""
		if asks != ex.AsksForBucket {
			t.Errorf("%s: asks for the bucket: %v", ex.Name, asks)
		}
	}
}
