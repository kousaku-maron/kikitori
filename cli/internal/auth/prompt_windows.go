//go:build windows

package auth

import (
	"bufio"
	"fmt"
	"io"
	"os"
	"os/signal"
	"syscall"
	"time"
	"unsafe"
)

const enableEchoInput = 0x0004

var (
	kernel32           = syscall.NewLazyDLL("kernel32.dll")
	procGetConsoleMode = kernel32.NewProc("GetConsoleMode")
	procSetConsoleMode = kernel32.NewProc("SetConsoleMode")

	procFlushConsoleInputBuffer = kernel32.NewProc("FlushConsoleInputBuffer")
)

// isTerminal is false for NUL, which a script or a scheduled job has as its input.
func isTerminal(f *os.File) bool {
	var mode uint32
	r1, _, _ := procGetConsoleMode.Call(f.Fd(), uintptr(unsafe.Pointer(&mode)))
	return r1 != 0
}

// readTerminal reads one line. When it is hidden, the rest of a paste of more lines is dropped, so
// that it does not come up in the next question.
func readTerminal(f *os.File, hidden bool, ask func()) (string, error) {
	if !hidden {
		ask()
		return readLine(f)
	}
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
			_, _ = fmt.Fprintln(os.Stderr)
			os.Exit(130)
		case <-done:
		}
	}()
	defer func() {
		close(done)
		signal.Stop(sigCh)
		restore()
	}()

	ask()
	line, err := readLine(f)
	time.Sleep(100 * time.Millisecond)
	_, _, _ = procFlushConsoleInputBuffer.Call(handle)
	return line, err
}

// readLine returns io.EOF when there is nothing more to read.
func readLine(f *os.File) (string, error) {
	line, err := bufio.NewReader(f).ReadString('\n')
	if err == io.EOF && line != "" {
		err = nil
	}
	return line, err
}
