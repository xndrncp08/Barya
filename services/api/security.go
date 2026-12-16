package main

import (
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"net/http"
	"regexp"
	"strings"
	"time"
)

// Account security on Supabase Auth: TOTP factors, step-up to assurance level 2, recent authentication for
// sensitive changes, and session controls. An account with a verified factor reaches wallet data only from a
// session that used the factor; Barya stores no secrets of its own.

var (
	errInvalidCode  = errors.New("invalid verification code")
	errCodeRequired = errors.New("verification code required")
	errStale        = errors.New("recent authentication required")
	codePattern     = regexp.MustCompile(`^[0-9]{6}$`)
)

const defaultRecentWindow = 10 * time.Minute

type upstreamFactor struct {
	ID           string `json:"id"`
	FriendlyName string `json:"friendly_name"`
	FactorType   string `json:"factor_type"`
	Status       string `json:"status"`
	CreatedAt    string `json:"created_at"`
}

func (u upstreamUser) verifiedFactors() []upstreamFactor {
	found := []upstreamFactor{}
	for _, factor := range u.Factors {
		if factor.FactorType == "totp" && factor.Status == "verified" {
			found = append(found, factor)
		}
	}
	return found
}

// sessionStrength reads the assurance level and the latest sign-in event from a token that was already verified.
func sessionStrength(token string) (string, time.Time) {
	parts := strings.Split(token, ".")
	if len(parts) != 3 {
		return "", time.Time{}
	}
	payload, err := base64.RawURLEncoding.DecodeString(parts[1])
	var claims struct {
		AAL string `json:"aal"`
		AMR []struct {
			Timestamp int64 `json:"timestamp"`
		} `json:"amr"`
	}
	if err != nil || json.Unmarshal(payload, &claims) != nil {
		return "", time.Time{}
	}
	var last time.Time
	for _, method := range claims.AMR {
		if at := time.Unix(method.Timestamp, 0); at.After(last) {
			last = at
		}
	}
	return claims.AAL, last
}

// emailLinkSignIn returns when a session was signed in from an email link, or the zero time. Supabase records
// every link it verifies, recovery included, as "otp"; "recovery" covers releases that name it. The token comes
// straight from Supabase, so its claims are read without checking the signature again.
func emailLinkSignIn(token string) time.Time {
	parts := strings.Split(token, ".")
	if len(parts) != 3 {
		return time.Time{}
	}
	payload, err := base64.RawURLEncoding.DecodeString(parts[1])
	var claims struct {
		AMR []struct {
			Method    string `json:"method"`
			Timestamp int64  `json:"timestamp"`
		} `json:"amr"`
	}
	if err != nil || json.Unmarshal(payload, &claims) != nil {
		return time.Time{}
	}
	var last int64
	for _, claim := range claims.AMR {
		if (claim.Method == "otp" || claim.Method == "recovery") && claim.Timestamp > last {
			last = claim.Timestamp
		}
	}
	if last == 0 {
		return time.Time{}
	}
	return time.Unix(last, 0)
}

// strengthen records the session's assurance and whether the account still needs a second factor. Without a
// known factor list it asks the database (hosted) or Supabase, and fails closed when neither answers.
func (a authenticator) strengthen(ctx context.Context, identity *user, token string, factorsKnown bool) error {
	if identity.Demo {
		return nil
	}
	identity.aal, identity.lastAuth = sessionStrength(token)
	if identity.aal == "aal2" {
		identity.factors = true
		return nil
	}
	if !factorsKnown {
		var err error
		if a.factorCheck != nil {
			identity.factors, err = a.factorCheck(ctx, identity.ID)
		} else {
			var upstream upstreamUser
			err = a.call(ctx, http.MethodGet, "/user", token, "", nil, &upstream)
			identity.factors = len(upstream.verifiedFactors()) > 0
		}
		if err != nil {
			return errAuthUnavailable
		}
	}
	if identity.factors {
		identity.MFA = "required"
	}
	return nil
}

func (a authenticator) window() time.Duration {
	if a.recentWindow == 0 {
		return defaultRecentWindow
	}
	return a.recentWindow
}

func (a authenticator) recent(identity user) bool {
	return !identity.lastAuth.IsZero() && time.Since(identity.lastAuth) <= a.window()
}

func (a authenticator) recentUntil(identity user) int64 {
	if identity.lastAuth.IsZero() {
		return 0
	}
	return identity.lastAuth.Add(a.window()).Unix()
}

// recoverySession reports whether a session came from a recovery link: Supabase sent the account a recovery link,
// then an email link signed the session in, both within the recent window. Supabase records every email link as
// "otp" and sends magic links with the recovery token, so a magic link counts too; both prove the same inbox.
// Signup and invitation links, password sessions and older links do not.
func (a authenticator) recoverySession(grant tokenGrant) bool {
	signedIn, sent := emailLinkSignIn(grant.AccessToken), grant.User.RecoverySentAt
	if signedIn.IsZero() || sent == nil {
		return false
	}
	// The sign-in time has whole seconds, so a link verified within the second it was sent reads as earlier.
	return time.Since(signedIn) <= a.window() && !sent.After(signedIn.Add(time.Second)) && signedIn.Sub(*sent) <= a.window()
}

// verifyCode challenges a factor and verifies a six-digit code, returning the assurance level 2 session.
func (a authenticator) verifyCode(ctx context.Context, token, userID, factorID, code string) (session, error) {
	if !codePattern.MatchString(code) {
		return session{}, errInvalidCode
	}
	if a.codes != nil {
		if err := a.codes.take(ctx, userID); err != nil {
			return session{}, err
		}
	}
	if factorID == "" {
		var upstream upstreamUser
		if err := a.call(ctx, http.MethodGet, "/user", token, "", nil, &upstream); err != nil {
			return session{}, err
		}
		verified := upstream.verifiedFactors()
		if len(verified) == 0 {
			return session{}, errInvalidCode
		}
		factorID = verified[0].ID
	}
	if !uuidPattern.MatchString(factorID) {
		return session{}, errInvalidCode
	}
	var challenge struct {
		ID string `json:"id"`
	}
	if err := a.call(ctx, http.MethodPost, "/factors/"+factorID+"/challenge", token, "", map[string]string{}, &challenge); err != nil {
		return session{}, err
	}
	var result tokenGrant
	err := a.call(ctx, http.MethodPost, "/factors/"+factorID+"/verify", token, "", map[string]string{"challenge_id": challenge.ID, "code": code}, &result)
	if errors.Is(err, errUnauthorized) {
		return session{}, errInvalidCode
	}
	if err != nil {
		return session{}, err
	}
	return result.session()
}

type securityFactor struct {
	ID           string `json:"id"`
	FriendlyName string `json:"friendlyName"`
	CreatedAt    string `json:"createdAt"`
}

func (s server) security(w http.ResponseWriter, r *http.Request, identity user) {
	if identity.Demo {
		writeAuthError(w, errAuthUnavailable)
		return
	}
	token, _ := bearerToken(r.Header.Get("Authorization"))
	var upstream upstreamUser
	if err := s.auth.call(r.Context(), http.MethodGet, "/user", token, "", nil, &upstream); err != nil {
		writeAuthError(w, err)
		return
	}
	factors := []securityFactor{}
	for _, factor := range upstream.verifiedFactors() {
		factors = append(factors, securityFactor{ID: factor.ID, FriendlyName: factor.FriendlyName, CreatedAt: factor.CreatedAt})
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"email": identity.Email, "mfa": identity.MFA, "assurance": identity.aal, "recentUntil": s.auth.recentUntil(identity), "factors": factors,
	})
}

// reauthenticate confirms the password, and the authenticator code when the account has one, and returns a fresh
// session; the previous session is ended so confirmations do not accumulate sessions.
func (s server) reauthenticate(w http.ResponseWriter, r *http.Request, identity user) {
	var input struct {
		Password string `json:"password"`
		Code     string `json:"code"`
	}
	if !readJSON(w, r, &input, 4<<10) {
		return
	}
	if identity.Demo || identity.Email == "" || input.Password == "" || len(input.Password) > 1024 {
		writeProblem(w, http.StatusBadRequest, "invalid_request", "Enter your current password.")
		return
	}
	address := s.auth.address.of(r)
	fresh, err := s.auth.exchange(r.Context(), sessionRequest{Email: identity.Email, Password: input.Password}, address)
	if errors.Is(err, errUnauthorized) && !errors.Is(err, errUnconfirmed) {
		writeProblem(w, http.StatusUnauthorized, "wrong_password", "That password is not correct.")
		return
	}
	if err != nil {
		writeAccountError(w, err)
		return
	}
	if fresh.User.ID != identity.ID {
		writeAuthError(w, errUnauthorized)
		return
	}
	if fresh.User.MFA == "required" {
		if input.Code == "" {
			writeAccountError(w, errCodeRequired)
			return
		}
		if fresh, err = s.auth.verifyCode(r.Context(), fresh.AccessToken, identity.ID, "", input.Code); err != nil {
			writeAccountError(w, err)
			return
		}
	}
	_ = s.auth.signOut(r.Context(), r.Header.Get("Authorization"))
	writeJSON(w, http.StatusOK, fresh)
}

func (s server) verifyFactor(w http.ResponseWriter, r *http.Request, identity user) {
	var input struct {
		FactorID string `json:"factorId"`
		Code     string `json:"code"`
	}
	if !readJSON(w, r, &input, 4<<10) {
		return
	}
	token, _ := bearerToken(r.Header.Get("Authorization"))
	result, err := s.auth.verifyCode(r.Context(), token, identity.ID, strings.ToLower(input.FactorID), input.Code)
	if err != nil {
		writeAccountError(w, err)
		return
	}
	writeJSON(w, http.StatusOK, result)
}

// enrollFactor starts a TOTP enrollment. It needs a recent sign-in, and an account that already has a factor
// reaches this route only at assurance level 2. Abandoned enrollments are cleared first.
func (s server) enrollFactor(w http.ResponseWriter, r *http.Request, identity user) {
	if !s.auth.recent(identity) {
		writeAccountError(w, errStale)
		return
	}
	token, _ := bearerToken(r.Header.Get("Authorization"))
	var upstream upstreamUser
	if err := s.auth.call(r.Context(), http.MethodGet, "/user", token, "", nil, &upstream); err != nil {
		writeAuthError(w, err)
		return
	}
	for _, factor := range upstream.Factors {
		if factor.Status != "verified" && uuidPattern.MatchString(factor.ID) {
			_ = s.auth.call(r.Context(), http.MethodDelete, "/factors/"+factor.ID, token, "", nil, &struct{}{})
		}
	}
	var result struct {
		ID   string `json:"id"`
		TOTP struct {
			QRCode string `json:"qr_code"`
			Secret string `json:"secret"`
			URI    string `json:"uri"`
		} `json:"totp"`
	}
	name := "Authenticator " + time.Now().UTC().Format("2006-01-02 15:04:05")
	if err := s.auth.call(r.Context(), http.MethodPost, "/factors", token, "",
		map[string]string{"factor_type": "totp", "issuer": "Barya", "friendly_name": name}, &result); err != nil {
		writeAccountError(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]string{"factorId": result.ID, "secret": result.TOTP.Secret, "uri": result.TOTP.URI, "qrCode": result.TOTP.QRCode})
}

func (s server) removeFactor(w http.ResponseWriter, r *http.Request, identity user) {
	var input struct {
		FactorID string `json:"factorId"`
	}
	if !readJSON(w, r, &input, 4<<10) {
		return
	}
	if !uuidPattern.MatchString(strings.ToLower(input.FactorID)) {
		writeProblem(w, http.StatusBadRequest, "invalid_request", "Choose an authenticator to remove.")
		return
	}
	if !s.auth.recent(identity) {
		writeAccountError(w, errStale)
		return
	}
	token, _ := bearerToken(r.Header.Get("Authorization"))
	if err := s.auth.call(r.Context(), http.MethodDelete, "/factors/"+strings.ToLower(input.FactorID), token, "", nil, &struct{}{}); err != nil {
		writeAccountError(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]bool{"removed": true})
}

// revokeSessions signs out the account's other sessions, or every session including this one.
func (s server) revokeSessions(w http.ResponseWriter, r *http.Request, identity user) {
	var input struct {
		Scope string `json:"scope"`
	}
	if !readJSON(w, r, &input, 1<<10) {
		return
	}
	if input.Scope != "others" && input.Scope != "global" {
		writeProblem(w, http.StatusBadRequest, "invalid_request", "Choose other devices or every device.")
		return
	}
	if identity.Demo {
		writeAuthError(w, errAuthUnavailable)
		return
	}
	token, _ := bearerToken(r.Header.Get("Authorization"))
	if err := s.auth.call(r.Context(), http.MethodPost, "/logout?scope="+input.Scope, token, "", nil, nil); err != nil {
		writeAuthError(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"signedOut": true, "scope": input.Scope})
}
