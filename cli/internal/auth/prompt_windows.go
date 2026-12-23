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

// isTerminal is false for NUL, which a script or a scheduled job has as its input.
func isTerminal(f *os.File) bool {
	var mode uint32
	r1, _, _ := procGetConsoleMode.Call(f.Fd(), uintptr(unsafe.Pointer(&mode)))
	return r1 != 0
}

func readSecretNoEcho(f *os.File) (string, error) {
	handle := f.Fd()
	var mode uint32
	r1, _, err := procGetConsoleMode.Call(handle, uintptr(unsafe.Pointer(&mode)))
	if r1 == 0 {
		return "", fmt.Errorf("cannot read the console mode: %w", err)
	}
	newMode := mode &^ enableEchoInput
	r1, _, err = procSetConsoleMode.Call(handle, uintptr(newMode))
	if r1 == 0 {
		return "", fmt.Errorf("cannot turn off the echo of the console: %w", err)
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
