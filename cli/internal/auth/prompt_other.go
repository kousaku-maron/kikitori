//go:build !darwin && !linux && !windows

package auth

import (
	"bufio"
	"fmt"
	"io"
	"os"
)

func isTerminal(f *os.File) bool {
	info, err := f.Stat()
	return err == nil && info.Mode()&os.ModeCharDevice != 0
}

func readTerminal(f *os.File, hidden bool, ask func()) (string, error) {
	if hidden {
		return "", fmt.Errorf("this system cannot hide what you type. Pass --secret-stdin or --secret-access-key")
	}
	ask()
	line, err := bufio.NewReader(f).ReadString('\n')
	if err == io.EOF && line != "" {
		err = nil
	}
	return line, err
}
