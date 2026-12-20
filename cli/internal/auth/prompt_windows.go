//go:build windows

package auth

import (
	"bufio"
	"fmt"
	"io"
	"os"
	"os/signal"
	"strings"
	"syscall"
	"unsafe"
)

const enableEchoInput = 0x0004

var (
	kernel32           = syscall.NewLazyDLL("kernel32.dll")
	procGetConsoleMode = kernel32.NewProc("GetConsoleMode")
	procSetConsoleMode = kernel32.NewProc("SetConsoleMode")
)

func readSecretNoEcho(f *os.File) (string, error) {
	handle := f.Fd()
	var mode uint32
	r1, _, err := procGetConsoleMode.Call(handle, uintptr(unsafe.Pointer(&mode)))
	if r1 == 0 {
		return "", fmt.Errorf("コンソールモードを取得できませんでした: %w", err)
	}
	newMode := mode &^ enableEchoInput
	r1, _, err = procSetConsoleMode.Call(handle, uintptr(newMode))
	if r1 == 0 {
		return "", fmt.Errorf("コンソールのエコーバックを無効化できませんでした: %w", err)
	}

	restore := func() {
		_, _, _ = procSetConsoleMode.Call(handle, uintptr(mode))
	}

	sigCh := make(chan os.Signal, 1)
	signal.Notify(sigCh, os.Interrupt)
	done := make(chan struct{})
	go func() {
		select {
		case <-sigCh:
			restore()
			os.Exit(130)
		case <-done:
		}
	}()
	defer func() {
		close(done)
		signal.Stop(sigCh)
		restore()
	}()

	line, readErr := bufio.NewReader(f).ReadString('\n')
	if readErr != nil && readErr != io.EOF {
		return "", readErr
	}
	return strings.TrimRight(line, "\r\n"), nil
}
