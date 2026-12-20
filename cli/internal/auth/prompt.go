package auth

import (
	"bufio"
	"fmt"
	"io"
	"os"
	"strings"
)

// Prompter reads line and secret inputs, disabling terminal echo when reading
// secrets from an interactive terminal.
type Prompter struct {
	In     io.Reader
	Out    io.Writer
	reader *bufio.Reader
	file   *os.File
	isTTY  bool
}

// NewPrompter creates a Prompter backed by in and out.
func NewPrompter(in io.Reader, out io.Writer) *Prompter {
	p := &Prompter{
		In:     in,
		Out:    out,
		reader: bufio.NewReader(in),
	}
	if f, ok := in.(*os.File); ok {
		if fi, err := f.Stat(); err == nil && (fi.Mode()&os.ModeCharDevice) != 0 {
			p.file = f
			p.isTTY = true
		}
	}
	return p
}

// IsTTY reports whether the input is connected to an interactive terminal.
func (p *Prompter) IsTTY() bool {
	return p.isTTY
}

// ReadLine prints prompt and reads a trimmed line.
func (p *Prompter) ReadLine(prompt string) (string, error) {
	if _, err := fmt.Fprint(p.Out, prompt); err != nil {
		return "", err
	}
	line, err := p.reader.ReadString('\n')
	if err != nil && err != io.EOF {
		return "", err
	}
	if err == io.EOF && line == "" {
		return "", fmt.Errorf("入力が途中で終了しました")
	}
	return strings.TrimSpace(line), nil
}

// ReadSecret prints prompt and reads a secret without echoing characters on a TTY.
func (p *Prompter) ReadSecret(prompt string) (string, error) {
	if _, err := fmt.Fprint(p.Out, prompt); err != nil {
		return "", err
	}
	if p.isTTY && p.file != nil {
		secret, err := readSecretNoEcho(p.file)
		_, _ = fmt.Fprintln(p.Out)
		if err != nil {
			return "", err
		}
		return strings.TrimSpace(secret), nil
	}
	line, err := p.reader.ReadString('\n')
	if err != nil && err != io.EOF {
		return "", err
	}
	if err == io.EOF && line == "" {
		return "", fmt.Errorf("Secret Access Key の入力が途中で終了しました")
	}
	return strings.TrimSpace(line), nil
}
