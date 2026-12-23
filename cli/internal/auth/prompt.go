package auth

import (
	"bufio"
	"errors"
	"fmt"
	"io"
	"os"
	"strings"
)

var errInputEnded = errors.New("the input ended too early")

// Prompter asks for values. On a terminal it can hide what is typed.
type Prompter struct {
	out    io.Writer
	reader *bufio.Reader
	tty    *os.File // nil when the input is not a terminal
}

// NewPrompter creates a Prompter backed by in and out.
func NewPrompter(in io.Reader, out io.Writer) *Prompter {
	p := &Prompter{out: out, reader: bufio.NewReader(in)}
	if f, ok := in.(*os.File); ok && isTerminal(f) {
		p.tty = f
	}
	return p
}

// IsTTY reports whether the input is connected to an interactive terminal.
func (p *Prompter) IsTTY() bool { return p.tty != nil }

// ReadLine prints prompt and reads a trimmed line.
func (p *Prompter) ReadLine(prompt string) (string, error) {
	if _, err := fmt.Fprint(p.out, prompt); err != nil {
		return "", err
	}
	line, err := p.reader.ReadString('\n')
	if err != nil && err != io.EOF {
		return "", err
	}
	if err == io.EOF && line == "" {
		return "", errInputEnded
	}
	return strings.TrimSpace(line), nil
}

// ReadPasted prints prompt and reads a trimmed value. On a terminal, the lines of one paste stay
// together, so that a line break in the middle can be found, and hidden shows nothing of them.
func (p *Prompter) ReadPasted(prompt string, hidden bool) (string, error) {
	if p.tty == nil {
		return p.ReadLine(prompt)
	}
	value, err := readTerminal(p.tty, hidden, func() { _, _ = fmt.Fprint(p.out, prompt) })
	if hidden {
		_, _ = fmt.Fprintln(p.out)
	}
	if err == io.EOF {
		err = errInputEnded
	}
	return strings.TrimSpace(value), err
}
