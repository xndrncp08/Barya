package main

import (
	"bytes"
	"context"
	"crypto/subtle"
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
}

type upstreamUser struct {
	ID          string `json:"id"`
	Email       string `json:"email"`
	IsAnonymous bool   `json:"is_anonymous"`
}

func (u upstreamUser) identity() (user, error) {
	if u.IsAnonymous || !uuidPattern.MatchString(u.ID) || strings.EqualFold(u.ID, demoID) {
		return user{}, errUnauthorized
	}
	return user{ID: strings.ToLower(u.ID), Email: u.Email}, nil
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

func (a authenticator) authenticate(ctx context.Context, header string) (user, error) {
	scheme, token, ok := strings.Cut(header, " ")
	if !ok || !strings.EqualFold(scheme, "Bearer") || token == "" || len(token) > 8192 ||
		strings.ContainsAny(token, " \t\r\n") {
		return user{}, errUnauthorized
	}
	if a.demoKey != "" {
		if subtle.ConstantTimeCompare([]byte(token), []byte(a.demoKey)) == 1 {
			return user{ID: demoID, Demo: true}, nil
		}
		return user{}, errUnauthorized
	}

	var upstream upstreamUser
	if err := a.call(ctx, http.MethodGet, "/user", token, nil, &upstream); err != nil {
		return user{}, err
	}
	return upstream.identity()
}

func (a authenticator) exchange(ctx context.Context, input sessionRequest) (session, error) {
	if a.demoKey != "" {
		return session{}, errAuthUnavailable
	}
	path := "/token?grant_type=password"
	payload := map[string]string{"email": input.Email, "password": input.Password}
	if input.RefreshToken != "" {
		path = "/token?grant_type=refresh_token"
		payload = map[string]string{"refresh_token": input.RefreshToken}
	}
	var result struct {
		AccessToken  string       `json:"access_token"`
		RefreshToken string       `json:"refresh_token"`
		ExpiresIn    int64        `json:"expires_in"`
		User         upstreamUser `json:"user"`
	}
	if err := a.call(ctx, http.MethodPost, path, "", payload, &result); err != nil {
		return session{}, err
	}
	identity, err := result.User.identity()
	if err != nil {
		return session{}, err
	}
	if result.AccessToken == "" || result.RefreshToken == "" || result.ExpiresIn < 1 {
		return session{}, errAuthUnavailable
	}
	return session{AccessToken: result.AccessToken, RefreshToken: result.RefreshToken,
		ExpiresIn: result.ExpiresIn, User: identity}, nil
}

func (a authenticator) call(ctx context.Context, method, path, token string, payload map[string]string, result any) error {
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
	switch response.StatusCode {
	case http.StatusBadRequest, http.StatusUnauthorized, http.StatusForbidden, http.StatusUnprocessableEntity:
		return errUnauthorized
	case http.StatusTooManyRequests:
		return errAuthLimited
	case http.StatusOK:
		if err := json.NewDecoder(io.LimitReader(response.Body, 1<<20)).Decode(result); err != nil {
			return errAuthUnavailable
		}
		return nil
	default:
		return errAuthUnavailable
	}
}
