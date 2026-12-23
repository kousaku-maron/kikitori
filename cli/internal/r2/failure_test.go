package r2

import (
	"encoding/json"
	"os"
	"testing"
)

// The app reads the same examples.
func TestCodesMeanWhatTheAppSays(t *testing.T) {
	data, err := os.ReadFile("../auth/testdata/r2-key-rules.json")
	if err != nil {
		t.Fatal(err)
	}
	var rules struct {
		Refusals []struct {
			Code  string
			Means Refusal
		}
	}
	if err := json.Unmarshal(data, &rules); err != nil || len(rules.Refusals) == 0 {
		t.Fatalf("%v, %v", rules, err)
	}
	for _, ex := range rules.Refusals {
		if got := refusalOf(ex.Code); got != ex.Means {
			t.Errorf("%q: got %s, want %s", ex.Code, got, ex.Means)
		}
	}
}
