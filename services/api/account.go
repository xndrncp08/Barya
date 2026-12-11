package main

import (
	"context"
	"errors"
	"net/http"
	"net/mail"
	"strings"
)

// Account lifecycle through Supabase Auth: sign-up with email confirmation, resending the confirmation,
// password recovery, email-link verification and password change. Sign-up, resend and recovery answer
// the same way whether or not an address has an account, so they cannot be used to discover accounts.

var (
	errUnconfirmed  = errors.New("email not confirmed")
	errLinkExpired  = errors.New("link expired or already used")
	errWeakPassword = errors.New("password rejected by policy")
	errSamePassword = errors.New("password unchanged")
)

// upstreamError keeps Supabase's error code while matching the broker's sentinel errors.
type upstreamError struct {
	status int
	code   string
}

func (e *upstreamError) Error() string { return "supabase auth: " + e.code }

func (e *upstreamError) Is(target error) bool {
	switch {
	case e.status == http.StatusTooManyRequests:
		return target == errAuthLimited
	case e.code == "email_not_confirmed":
		return target == errUnconfirmed || target == errUnauthorized
	case e.code == "otp_expired" || e.code == "flow_state_expired" || e.code == "flow_state_not_found":
		return target == errLinkExpired
	case e.code == "weak_password":
		return target == errWeakPassword
	case e.code == "same_password":
		return target == errSamePassword
	}
	return target == errUnauthorized
}

type accountRequest struct {
	Email    string `json:"email"`
	Password string `json:"password"`
}

type verifyRequest struct {
	TokenHash string `json:"tokenHash"`
	Type      string `json:"type"`
}

type verified struct {
	session
	Recovery bool `json:"recovery"`
}

func validEmail(address string) bool {
	if address == "" || len(address) > 254 || strings.ContainsAny(address, " \t\r\n<>\"(),;:\\[]") {
		return false
	}
	parsed, err := mail.ParseAddress(address)
	if err != nil || parsed.Address != address {
		return false
	}
	at := strings.LastIndex(address, "@")
	domain := address[at+1:]
	return at > 0 && strings.Contains(domain, ".") && !strings.HasPrefix(domain, ".") && !strings.HasSuffix(domain, ".")
}

// passwordProblem enforces the configured Supabase policy (12 characters with lower- and upper-case
// letters and digits), bcrypt's 72-byte limit, and keeps the email's name out of the password.
func passwordProblem(password, email string) string {
	if len(password) < 12 {
		return "Use at least 12 characters."
	}
	if len(password) > 72 {
		return "Use at most 72 bytes."
	}
	var lower, upper, digit bool
	for _, r := range password {
		lower = lower || r >= 'a' && r <= 'z'
		upper = upper || r >= 'A' && r <= 'Z'
		digit = digit || r >= '0' && r <= '9'
	}
	if !lower || !upper || !digit {
		return "Mix upper- and lower-case letters with at least one digit."
	}
	if name, _, ok := strings.Cut(strings.ToLower(email), "@"); ok && len(name) >= 4 && strings.Contains(strings.ToLower(password), name) {
		return "Keep your email address out of the password."
	}
	return ""
}

// limitEmail spends one email budget per address and one per email address, so neither a single
// client nor many clients can flood one inbox.
func (a authenticator) limitEmail(ctx context.Context, clientIP, email string) error {
	if a.senders == nil {
		return nil
	}
	if err := a.senders.take(ctx, limitKey(clientIP)); err != nil {
		return err
	}
	return a.emails.take(ctx, strings.ToLower(email))
}

func (a authenticator) signUp(ctx context.Context, input accountRequest, clientIP string) error {
	if a.demoKey != "" {
		return errAuthUnavailable
	}
	if err := a.limitEmail(ctx, clientIP, input.Email); err != nil {
		return err
	}
	// With confirmations on, Supabase answers an existing address like a new one and sends no second
	// account, so the response cannot reveal whether the address is registered.
	err := a.call(ctx, http.MethodPost, "/signup", "", clientIP, map[string]string{"email": input.Email, "password": input.Password}, &struct{}{})
	return quiet(err, errWeakPassword)
}

func (a authenticator) resend(ctx context.Context, email, clientIP string) error {
	if a.demoKey != "" {
		return errAuthUnavailable
	}
	if err := a.limitEmail(ctx, clientIP, email); err != nil {
		return err
	}
	return quiet(a.call(ctx, http.MethodPost, "/resend", "", clientIP, map[string]string{"type": "signup", "email": email}, &struct{}{}))
}

func (a authenticator) recover(ctx context.Context, email, clientIP string) error {
	if a.demoKey != "" {
		return errAuthUnavailable
	}
	if err := a.limitEmail(ctx, clientIP, email); err != nil {
		return err
	}
	return quiet(a.call(ctx, http.MethodPost, "/recover", "", clientIP, map[string]string{"email": email}, &struct{}{}))
}

// quiet hides provider answers that depend on whether an address has an account. Supabase's per-address
// email limit, for example, only trips for addresses it recently emailed, so it is reported as accepted;
// Barya's own limits apply to every address alike and are spent before the call.
func quiet(err error, keep ...error) error {
	if errors.Is(err, errAuthUnavailable) {
		return err
	}
	for _, target := range keep {
		if errors.Is(err, target) {
			return err
		}
	}
	return nil
}

// verify exchanges a one-time email link for a session. A recovery session may only set a new password.
func (a authenticator) verify(ctx context.Context, input verifyRequest, clientIP string) (verified, error) {
	if a.demoKey != "" {
		return verified{}, errAuthUnavailable
	}
	if a.verifications != nil {
		if err := a.verifications.take(ctx, limitKey(clientIP)); err != nil {
			return verified{}, err
		}
	}
	var result tokenGrant
	if err := a.call(ctx, http.MethodPost, "/verify", "", clientIP, map[string]string{"type": input.Type, "token_hash": input.TokenHash}, &result); err != nil {
		if errors.Is(err, errUnauthorized) {
			return verified{}, errLinkExpired
		}
		return verified{}, err
	}
	current, err := result.session()
	return verified{session: current, Recovery: input.Type == "recovery"}, err
}

// changePassword sets a new password for the token's user and ends every session, the caller's included, so a
// recovery session cannot outlive the reset and a stolen session cannot survive it.
func (a authenticator) changePassword(ctx context.Context, header, password string) error {
	if a.demoKey != "" {
		return errAuthUnavailable
	}
	token, err := bearerToken(header)
	if err != nil {
		return err
	}
	if err := a.call(ctx, http.MethodPut, "/user", token, "", map[string]string{"password": password}, &struct{}{}); err != nil {
		return err
	}
	// The password already changed; failing to end sessions is reported but does not undo it.
	if err := a.call(ctx, http.MethodPost, "/logout?scope=global", token, "", nil, nil); err != nil && !errors.Is(err, errUnauthorized) {
		return errAuthUnavailable
	}
	return nil
}

func (s server) signUp(w http.ResponseWriter, r *http.Request) {
	var input accountRequest
	if !readJSON(w, r, &input, 16<<10) {
		return
	}
	input.Email = strings.TrimSpace(input.Email)
	if !validEmail(input.Email) {
		writeProblem(w, http.StatusBadRequest, "invalid_email", "Enter an email address like name@example.com.")
		return
	}
	if problem := passwordProblem(input.Password, input.Email); problem != "" {
		writeProblem(w, http.StatusBadRequest, "weak_password", problem)
		return
	}
	if err := s.auth.signUp(r.Context(), input, s.auth.address.of(r)); err != nil {
		writeAccountError(w, err)
		return
	}
	writeJSON(w, http.StatusAccepted, map[string]string{"status": "check_email"})
}

func (s server) emailOnly(send func(context.Context, string, string) error) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		var input accountRequest
		if !readJSON(w, r, &input, 4<<10) {
			return
		}
		input.Email = strings.TrimSpace(input.Email)
		if !validEmail(input.Email) || input.Password != "" {
			writeProblem(w, http.StatusBadRequest, "invalid_email", "Enter an email address like name@example.com.")
			return
		}
		if err := send(r.Context(), input.Email, s.auth.address.of(r)); err != nil {
			writeAccountError(w, err)
			return
		}
		writeJSON(w, http.StatusAccepted, map[string]string{"status": "check_email"})
	}
}

func (s server) verifyLink(w http.ResponseWriter, r *http.Request) {
	var input verifyRequest
	if !readJSON(w, r, &input, 4<<10) {
		return
	}
	if (input.Type != "signup" && input.Type != "recovery") || input.TokenHash == "" || len(input.TokenHash) > 256 {
		writeProblem(w, http.StatusBadRequest, "invalid_request", "This link is incomplete. Open the latest email from Barya.")
		return
	}
	result, err := s.auth.verify(r.Context(), input, s.auth.address.of(r))
	if err != nil {
		writeAccountError(w, err)
		return
	}
	writeJSON(w, http.StatusOK, result)
}

func (s server) changePassword(w http.ResponseWriter, r *http.Request, identity user) {
	var input accountRequest
	if !readJSON(w, r, &input, 4<<10) {
		return
	}
	if problem := passwordProblem(input.Password, identity.Email); problem != "" {
		writeProblem(w, http.StatusBadRequest, "weak_password", problem)
		return
	}
	if err := s.auth.changePassword(r.Context(), r.Header.Get("Authorization"), input.Password); err != nil {
		writeAccountError(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]bool{"changed": true})
}

func writeAccountError(w http.ResponseWriter, err error) {
	switch {
	case errors.Is(err, errAuthLimited):
		writeProblem(w, http.StatusTooManyRequests, "rate_limited", "Too many attempts. Wait a few minutes, then try again.")
	case errors.Is(err, errLinkExpired):
		writeProblem(w, http.StatusGone, "link_expired", "This link has expired or was already used. Request a new one.")
	case errors.Is(err, errWeakPassword):
		writeProblem(w, http.StatusBadRequest, "weak_password", "Choose a stronger password: at least 12 characters with upper- and lower-case letters and a digit.")
	case errors.Is(err, errSamePassword):
		writeProblem(w, http.StatusBadRequest, "same_password", "Choose a password you have not used for this account.")
	default:
		writeAuthError(w, err)
	}
}
