//go:build darwin || linux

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

func terminalState(fd uintptr, request uintptr, state *syscall.Termios) error {
	if _, _, errno := syscall.Syscall(syscall.SYS_IOCTL, fd, request, uintptr(unsafe.Pointer(state))); errno != 0 {
		return errno
	}
	return nil
}

// isTerminal is false for /dev/null, which a script or a scheduled job has as its input.
func isTerminal(f *os.File) bool {
	var state syscall.Termios
	return terminalState(f.Fd(), getTermios, &state) == nil
}

// readTerminal reads a line and what was pasted together with it. It returns io.EOF when there is
// nothing more to read. ask prints the question, once the terminal hides what is typed.
func readTerminal(f *os.File, hidden bool, ask func()) (string, error) {
	fd := f.Fd()
	var old syscall.Termios
	if err := terminalState(fd, getTermios, &old); err != nil {
		return "", fmt.Errorf("cannot read the terminal settings: %w", err)
	}
	restore := func() { _ = terminalState(fd, setTermios, &old) }

	signals := make(chan os.Signal, 1)
	signal.Notify(signals, os.Interrupt, syscall.SIGTERM)
	done := make(chan struct{})
	go func() {
		select {
		case <-signals:
			restore()
			_, _ = fmt.Fprintln(os.Stderr)
			os.Exit(130)
		case <-done:
		}
	}()
	defer func() {
		close(done)
		signal.Stop(signals)
		restore()
	}()

	state := old
	if hidden {
		state.Lflag &^= syscall.ECHO
		if err := terminalState(fd, setTermios, &state); err != nil {
			return "", fmt.Errorf("cannot turn off the echo of the terminal: %w", err)
		}
	}
	ask()
	line, err := bufio.NewReader(f).ReadString('\n')
	if err != nil && (err != io.EOF || line == "") {
		return "", err
	}

	// The rest of a paste is there already. Its last line may have no line end, so it is read
	// without waiting for one: until nothing comes for a tenth of a second.
	state.Lflag &^= syscall.ICANON | syscall.ECHO
	state.Cc[syscall.VMIN], state.Cc[syscall.VTIME] = 0, 1
	if err := terminalState(fd, setTermios, &state); err != nil {
		return line, nil
	}
	var rest strings.Builder
	buffer := make([]byte, 1024)
	for {
		n, err := syscall.Read(int(fd), buffer)
		if err == syscall.EINTR {
			continue
		}
		if err != nil || n <= 0 {
			return line + rest.String(), nil
		}
		rest.Write(buffer[:n])
	}
}
