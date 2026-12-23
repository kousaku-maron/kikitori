package auth

import "syscall"

const getTermios, setTermios uintptr = syscall.TCGETS, syscall.TCSETS
