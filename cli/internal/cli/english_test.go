package cli

import (
	"io/fs"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"testing"
)

// Japanese letters, and the punctuation that goes with them.
var japanese = regexp.MustCompile(`[\p{Han}\p{Hiragana}\p{Katakana}\x{3000}-\x{303F}\x{FF00}-\x{FFEF}]`)

// The words that the app writes for a speaker without a name. They are what a meeting says, not what
// the CLI says.
var speakerWords = strings.NewReplacer("自分", "", "相手", "")

// Everything the CLI prints is in these files. What a meeting holds comes from R2.
func TestTheCLISpeaksEnglish(t *testing.T) {
	root := filepath.Join("..", "..", "..")
	files := []string{
		filepath.Join(root, "scripts", "install-cli.sh"),
		filepath.Join(root, "skills", "kikitori-r2", "SKILL.md"),
	}
	err := filepath.WalkDir(filepath.Join(root, "cli"), func(path string, d fs.DirEntry, err error) error {
		if err == nil && strings.HasSuffix(path, ".go") && !strings.HasSuffix(path, "_test.go") {
			files = append(files, path)
		}
		return err
	})
	if err != nil || len(files) < 10 {
		t.Fatalf("found %d files: %v", len(files), err)
	}
	for _, path := range files {
		data, err := os.ReadFile(path)
		if err != nil {
			t.Fatal(err)
		}
		for i, line := range strings.Split(string(data), "\n") {
			if japanese.MatchString(speakerWords.Replace(line)) {
				t.Errorf("%s:%d: %s", path, i+1, strings.TrimSpace(line))
			}
		}
	}
}
