package auth

import "syscall"

const getTermios, setTermios uintptr = syscall.TIOCGETA, syscall.TIOCSETA
