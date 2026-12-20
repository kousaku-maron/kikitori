//go:build !darwin && !linux && !windows

package auth

import (
	"fmt"
	"os"
)

func readSecretNoEcho(_ *os.File) (string, error) {
	return "", fmt.Errorf("この環境では対話式の伏せ字入力に対応していません。--secret-stdin または --secret-access-key を使用してください")
}
