package main

import (
	"strings"
	"testing"
)

func TestPasswordPolicyFollowsNIST(t *testing.T) {
	for _, c := range []struct{ password, want string }{
		{"short", "Use at least 15 characters. A few unrelated words make a strong, memorable passphrase."},
		{"plain lowercase passphrase", ""}, // no character-class rules
		{"Orbit-check-2026", ""},
		{"avery-river-lantern-7", "Keep your email address out of the password."},
		{"my barya wallet key", "Leave the word Barya out of the password."},
		{"aaaaaaaaaaaaaaaa", "Avoid repeated or sequential characters, such as aaaa or 1234."},
		{"horse-123456-battery", "Avoid repeated or sequential characters, such as aaaa or 1234."},
		{"lantern-zyxwvu-river", "Avoid repeated or sequential characters, such as aaaa or 1234."},
		{"PasswordPassword", "That password is too common. Choose something less predictable."},
		{"lantern river " + strings.Repeat("orbit ", 10), "Use at most 72 bytes."},
	} {
		if got := passwordProblem(c.password, "avery@barya.test"); got != c.want {
			t.Errorf("%q: got %q, want %q", c.password, got, c.want)
		}
	}
}
