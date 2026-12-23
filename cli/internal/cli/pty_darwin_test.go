package cli

import (
	"bytes"
	"os"
	"syscall"
	"unsafe"
)

// openPTY opens a terminal that a test types into.
func openPTY() (master, terminal *os.File, err error) {
	if master, err = os.OpenFile("/dev/ptmx", os.O_RDWR, 0); err != nil {
		return nil, nil, err
	}
	name := make([]byte, 128)
	for _, call := range []struct{ request, argument uintptr }{
		{syscall.TIOCPTYGRANT, 0}, {syscall.TIOCPTYUNLK, 0}, {syscall.TIOCPTYGNAME, uintptr(unsafe.Pointer(&name[0]))},
	} {
		if _, _, errno := syscall.Syscall(syscall.SYS_IOCTL, master.Fd(), call.request, call.argument); errno != 0 {
			return nil, nil, errno
		}
	}
	terminal, err = os.OpenFile(string(name[:bytes.IndexByte(name, 0)]), os.O_RDWR|syscall.O_NOCTTY, 0)
	return master, terminal, err
}

const getTermios = syscall.TIOCGETA
