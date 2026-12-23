//go:build !darwin && !linux && !windows

package auth

import (
	"fmt"
	"os"
)

func isTerminal(f *os.File) bool {
	info, err := f.Stat()
	return err == nil && info.Mode()&os.ModeCharDevice != 0
}

func readSecretNoEcho(_ *os.File) (string, error) {
	return "", fmt.Errorf("this system cannot hide what you type. Pass --secret-stdin or --secret-access-key")
}
