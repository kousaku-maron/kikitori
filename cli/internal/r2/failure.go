package r2

import (
	"crypto/tls"
	"crypto/x509"
	"errors"
	"fmt"
	"io"
	"net"
	"syscall"
)

// Refusal is why R2 answered 401 or 403, as far as the code in its answer tells
// (https://developers.cloudflare.com/r2/api/error-codes/). The app has the same ones in R2Refusal, and
// the tests of both read auth/testdata/r2-key-rules.json.
type Refusal string

const (
	NotAllowed  Refusal = "notAllowed"
	UnknownKey  Refusal = "unknownKey"
	WrongSecret Refusal = "wrongSecret"
	WrongClock  Refusal = "wrongClock"
	OtherReason Refusal = "other"
)

func refusalOf(code string) Refusal {
	switch code {
	case "AccessDenied":
		return NotAllowed
	case "Unauthorized", "InvalidAccessKeyId":
		return UnknownKey
	case "SignatureDoesNotMatch":
		return WrongSecret
	case "RequestTimeTooSkewed", "ExpiredRequest", "RequestExpired":
		return WrongClock
	default:
		return OtherReason
	}
}

// refused says what to do next, in the same words for every command. It never has the key, or what
// R2 answered besides its code.
func refused(status int, code, bucket string) error {
	switch refusalOf(code) {
	case NotAllowed:
		return fmt.Errorf("this key cannot read the bucket %q. Check the name of the bucket, and that the token has Object Read only (or Object Read & Write) for this bucket", bucket)
	case UnknownKey:
		return errors.New("R2 does not accept this key. Check the Access Key ID, and that the token has not expired and is not deleted")
	case WrongSecret:
		return errors.New("the Access Key ID and the Secret Access Key do not match. Paste both again, from the same token")
	case WrongClock:
		return errors.New("the clock of this computer seems to be wrong. Set the date and the time, and try again")
	}
	if code != "" {
		code = ", " + code
	}
	return fmt.Errorf("R2 refused access to the bucket %q (HTTP %d%s). Check the permission and the bucket of the token, the Access Key ID, and the Secret Access Key", bucket, status, code)
}

// unreachable names the reason but not the address, which holds the account ID.
func unreachable(err error) error {
	reason := "the network failed"
	var (
		dns         *net.DNSError
		timeout     net.Error
		certificate *tls.CertificateVerificationError
		authority   x509.UnknownAuthorityError
	)
	switch {
	case errors.As(err, &dns):
		reason = "the address was not found"
	case errors.As(err, &timeout) && timeout.Timeout():
		reason = "no answer in time"
	case errors.As(err, &certificate), errors.As(err, &authority):
		reason = "the certificate of the server is not trusted"
	case errors.Is(err, syscall.ECONNREFUSED):
		reason = "the connection was refused"
	case errors.Is(err, io.EOF), errors.Is(err, io.ErrUnexpectedEOF), errors.Is(err, syscall.ECONNRESET):
		reason = "the connection was cut"
	}
	return fmt.Errorf("cannot reach R2: %s. Check the network and the S3 Endpoint URL", reason)
}
