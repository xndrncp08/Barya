package main

import (
	"bytes"
	"context"
	"crypto/subtle"
	"encoding/base64"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"net/url"
	"strings"
	"time"
)

const demoID = "e14ff90b-e5d5-424c-b750-f3181a60b203"

var (
	errUnauthorized    = errors.New("unauthorized")
	errAuthUnavailable = errors.New("authentication unavailable")
	errAuthLimited     = errors.New("authentication rate limited")
)

type user struct {
	ID    string `json:"id"`
	Email string `json:"email,omitempty"`
	Demo  bool   `json:"demo,omitempty"`
	// MFA is "required" when the account has a verified factor that this session has not used.
	MFA      string `json:"mfa,omitempty"`
	aal      string
	lastAuth time.Time
	factors  bool
}

type upstreamUser struct {
	ID          string           `json:"id"`
	Email       string           `json:"email"`
	IsAnonymous bool             `json:"is_anonymous"`
	Factors     []upstreamFactor `json:"factors"`
}

func (u upstreamUser) identity() (user, error) {
	if u.IsAnonymous || !uuidPattern.MatchString(u.ID) || strings.EqualFold(u.ID, demoID) {
		return user{}, errUnauthorized
	}
	return user{ID: strings.ToLower(u.ID), Email: u.Email, factors: len(u.verifiedFactors()) > 0}, nil
}

type session struct {
	AccessToken  string `json:"accessToken"`
	RefreshToken string `json:"refreshToken"`
	ExpiresIn    int64  `json:"expiresIn"`
	User         user   `json:"user"`
}

type sessionRequest struct {
	Email        string `json:"email"`
	Password     string `json:"password"`
	RefreshToken string `json:"refreshToken"`
}

type authenticator struct {
	client  *http.Client
	baseURL string
	apiKey  string
	demoKey string
	// Hosted settings: secretKey lets the API forward each user's IP to Supabase Auth with
	// Sb-Forwarded-For; keys verifies access tokens locally; the limiters guard sign-in and refresh.
	secretKey string
	keys      *keySet
	address   clientAddress
	signIns   rateLimiter
	accounts  rateLimiter
	targets   rateLimiter
	refreshes rateLimiter
	// Account emails (sign-up, resend, recovery) per client address and per recipient, and link checks.
	senders       rateLimiter
	emails        rateLimiter
	verifications rateLimiter
	codes         rateLimiter
	sessions      sessionChecker
	factorCheck   func(ctx context.Context, userID string) (bool, error)
	// recentWindow bounds how long a sign-in counts as recent for sensitive changes; zero means the default.
	recentWindow time.Duration
	// webURL is the origin of the web app that completes email links; grants prove a reset link came from Barya.
	webURL string
	grants recoveryGrants
}

// hosting configures the production authentication path. A secret key is used only for token
// grants that carry the end user's IP, as Supabase's server-side guidance requires.
func (a authenticator) hosting(secretKey, proxySecret string, trustedHops int, verifyLocally bool) (authenticator, error) {
	if a.demoKey != "" {
		return a, nil
	}
	if secretKey != "" && !strings.HasPrefix(secretKey, "sb_secret_") {
		return authenticator{}, errors.New("SUPABASE_SECRET_KEY must be a Supabase secret API key")
	}
	if proxySecret != "" && len(proxySecret) < 32 {
		return authenticator{}, errors.New("BARYA_PROXY_SECRET must be at least 32 characters")
	}
	if trustedHops < 0 || trustedHops > 4 {
		return authenticator{}, errors.New("BARYA_TRUSTED_PROXY_HOPS must be between 0 and 4")
	}
	a.secretKey = secretKey
	a.address = clientAddress{proxySecret: []byte(proxySecret), trustedHops: trustedHops, now: time.Now}
	if verifyLocally {
		a.keys = newKeySet(a.client, a.baseURL)
	}
	a.signIns = newLimiter(10, 5*time.Minute, time.Now)
	// Per email and address, so a stranger cannot lock someone out; a looser per-email ceiling still
	// slows guessing spread across many addresses.
	a.accounts = newLimiter(5, 5*time.Minute, time.Now)
	a.targets = newLimiter(30, 5*time.Minute, time.Now)
	a.refreshes = newLimiter(30, 5*time.Minute, time.Now)
	a.senders = newLimiter(20, 15*time.Minute, time.Now)
	a.emails = newLimiter(5, 15*time.Minute, time.Now)
	a.verifications = newLimiter(20, 5*time.Minute, time.Now)
	a.grants = newMemoryGrants(time.Now)
	// Ten code attempts per user in five minutes: room for enrolling, signing in and confirming a change,
	// while bounding guesses at a six-digit code (NIST SP 800-63B caps consecutive failures at 100).
	a.codes = newLimiter(10, 5*time.Minute, time.Now)
	return a, nil
}

func newAuthenticator(baseURL, apiKey, demoKey string) (authenticator, error) {
	a := authenticator{baseURL: strings.TrimRight(baseURL, "/"), apiKey: apiKey, demoKey: demoKey}
	if demoKey != "" {
		if baseURL != "" || apiKey != "" || len(demoKey) < 16 || strings.ContainsAny(demoKey, " \t\r\n") {
			return authenticator{}, errors.New("set either a demo token of at least 16 characters or Supabase Auth")
		}
		return a, nil
	}
	parsed, err := url.Parse(a.baseURL)
	if err != nil || apiKey == "" || parsed.Host == "" || parsed.User != nil ||
		parsed.RawQuery != "" || parsed.Fragment != "" || parsed.Path != "" {
		return authenticator{}, errors.New("set SUPABASE_URL and SUPABASE_PUBLISHABLE_KEY")
	}
	local := parsed.Hostname() == "localhost" || parsed.Hostname() == "127.0.0.1" || parsed.Hostname() == "::1"
	if parsed.Scheme != "https" && !(local && parsed.Scheme == "http") {
		return authenticator{}, errors.New("Supabase Auth requires HTTPS")
	}
	if strings.HasPrefix(apiKey, "sb_secret_") {
		return authenticator{}, errors.New("configure a Supabase publishable key")
	}
	a.client = &http.Client{
		Timeout: 5 * time.Second,
		CheckRedirect: func(*http.Request, []*http.Request) error {
			return http.ErrUseLastResponse
		},
	}
	return a, nil
}

func bearerToken(header string) (string, error) {
	scheme, token, ok := strings.Cut(header, " ")
	if !ok || !strings.EqualFold(scheme, "Bearer") || token == "" || len(token) > 8192 ||
		strings.ContainsAny(token, " \t\r\n") {
		return "", errUnauthorized
	}
	return token, nil
}

func (a authenticator) authenticate(ctx context.Context, header string) (user, error) {
	token, err := bearerToken(header)
	if err != nil {
		return user{}, err
	}
	if a.demoKey != "" {
		if subtle.ConstantTimeCompare([]byte(token), []byte(a.demoKey)) == 1 {
			return user{ID: demoID, Demo: true}, nil
		}
		return user{}, errUnauthorized
	}

	if a.keys != nil {
		identity, sessionID, err := a.keys.verify(ctx, token)
		if !errors.Is(err, errNoSigningKeys) {
			if err != nil {
				return identity, err
			}
			if a.sessions == nil {
				return identity, a.strengthen(ctx, &identity, token, false)
			}
			// Fail closed: a session that cannot be confirmed active is not accepted.
			if sessionID == "" {
				return user{}, errUnauthorized
			}
			active, err := a.sessions(ctx, identity.ID, sessionID)
			if err != nil {
				return user{}, errAuthUnavailable
			}
			if !active {
				return user{}, errUnauthorized
			}
			return identity, a.strengthen(ctx, &identity, token, false)
		}
	}
	if a.sessions != nil {
		return user{}, errAuthUnavailable
	}
	var upstream upstreamUser
	if err := a.call(ctx, http.MethodGet, "/user", token, "", nil, &upstream); err != nil {
		return user{}, err
	}
	identity, err := upstream.identity()
	if err != nil {
		return user{}, err
	}
	return identity, a.strengthen(ctx, &identity, token, true)
}

func (a authenticator) exchange(ctx context.Context, input sessionRequest, clientIP string) (session, error) {
	if a.demoKey != "" {
		return session{}, errAuthUnavailable
	}
	if a.signIns != nil {
		var err error
		address := limitKey(clientIP)
		if input.RefreshToken != "" {
			err = a.refreshes.take(ctx, address)
		} else {
			email := strings.ToLower(input.Email)
			err = a.signIns.take(ctx, address)
			if err == nil {
				err = a.accounts.take(ctx, email+"|"+address)
			}
			if err == nil {
				err = a.targets.take(ctx, email)
			}
		}
		if err != nil {
			return session{}, err
		}
	}
	path := "/token?grant_type=password"
	payload := map[string]string{"email": input.Email, "password": input.Password}
	if input.RefreshToken != "" {
		path = "/token?grant_type=refresh_token"
		payload = map[string]string{"refresh_token": input.RefreshToken}
	}
	var result tokenGrant
	if err := a.call(ctx, http.MethodPost, path, "", clientIP, payload, &result); err != nil {
		return session{}, err
	}
	return result.session()
}

// tokenGrant is Supabase's session response for password, refresh and email-link grants.
type tokenGrant struct {
	AccessToken  string       `json:"access_token"`
	RefreshToken string       `json:"refresh_token"`
	ExpiresIn    int64        `json:"expires_in"`
	User         upstreamUser `json:"user"`
}

func (g tokenGrant) session() (session, error) {
	identity, err := g.User.identity()
	if err != nil {
		return session{}, err
	}
	if g.AccessToken == "" || g.RefreshToken == "" || g.ExpiresIn < 1 {
		return session{}, errAuthUnavailable
	}
	identity.aal, identity.lastAuth = sessionStrength(g.AccessToken)
	if identity.factors && identity.aal != "aal2" {
		identity.MFA = "required"
	}
	return session{AccessToken: g.AccessToken, RefreshToken: g.RefreshToken, ExpiresIn: g.ExpiresIn, User: identity}, nil
}

const localLogout = "/logout?scope=local"

func (a authenticator) signOut(ctx context.Context, header string) error {
	if a.demoKey != "" {
		_, err := a.authenticate(ctx, header)
		return err
	}
	token, err := bearerToken(header)
	if err != nil {
		return err
	}
	// Supabase can apply global logout to legacy tokens without a session ID. The provider
	// authenticates the token; this check only restricts which tokens we will forward.
	parts := strings.Split(token, ".")
	if len(parts) != 3 {
		return errUnauthorized
	}
	payload, err := base64.RawURLEncoding.DecodeString(parts[1])
	var claims accessClaims
	if err != nil || json.Unmarshal(payload, &claims) != nil || !uuidPattern.MatchString(claims.SessionID) {
		return errUnauthorized
	}
	return a.call(ctx, http.MethodPost, localLogout, token, "", nil, nil)
}

func (a authenticator) call(ctx context.Context, method, path, token, clientIP string, payload map[string]string, result any) error {
	var body io.Reader
	if payload != nil {
		data, err := json.Marshal(payload)
		if err != nil {
			return errAuthUnavailable
		}
		body = bytes.NewReader(data)
	}
	request, err := http.NewRequestWithContext(ctx, method, a.baseURL+"/auth/v1"+path, body)
	if err != nil {
		return errAuthUnavailable
	}
	request.Header.Set("apikey", a.apiKey)
	if a.secretKey != "" && clientIP != "" {
		request.Header.Set("apikey", a.secretKey)
		request.Header.Set("Sb-Forwarded-For", clientIP)
	}
	request.Header.Set("Accept", "application/json")
	if token != "" {
		request.Header.Set("Authorization", "Bearer "+token)
	}
	if payload != nil {
		request.Header.Set("Content-Type", "application/json")
	}
	response, err := a.client.Do(request)
	if err != nil {
		return errAuthUnavailable
	}
	defer response.Body.Close()
	if path == localLogout {
		switch response.StatusCode {
		case http.StatusNoContent, http.StatusOK:
			return nil
		case http.StatusUnauthorized, http.StatusForbidden, http.StatusNotFound:
			var problem struct {
				Code string `json:"error_code"`
			}
			if json.NewDecoder(io.LimitReader(response.Body, 4096)).Decode(&problem) == nil && problem.Code == "session_not_found" {
				return nil
			}
			return errUnauthorized
		}
	}
	switch response.StatusCode {
	case http.StatusBadRequest, http.StatusUnauthorized, http.StatusForbidden, http.StatusNotFound, http.StatusUnprocessableEntity, http.StatusTooManyRequests:
		var problem struct {
			Code string `json:"error_code"`
		}
		_ = json.NewDecoder(io.LimitReader(response.Body, 4096)).Decode(&problem)
		return &upstreamError{status: response.StatusCode, code: problem.Code}
	case http.StatusNoContent:
		return nil
	case http.StatusOK:
		if result == nil {
			return nil
		}
		if err := json.NewDecoder(io.LimitReader(response.Body, 1<<20)).Decode(result); err != nil {
			return errAuthUnavailable
		}
		return nil
	default:
		return errAuthUnavailable
	}
}
