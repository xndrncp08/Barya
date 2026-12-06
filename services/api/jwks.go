package main

import (
	"context"
	"crypto"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rsa"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"errors"
	"io"
	"math/big"
	"net/http"
	"slices"
	"strings"
	"sync"
	"time"
)

// keySet verifies Supabase access tokens locally against the project's published signing keys, so
// authenticating a request does not call Supabase Auth or consume its rate limits.
type keySet struct {
	client   *http.Client
	url      string
	issuer   string
	mu       sync.Mutex
	fetching sync.Mutex
	keys     map[string]crypto.PublicKey
	fetched  time.Time
	attempts time.Time
	now      func() time.Time
}

var errNoSigningKeys = errors.New("the project publishes no asymmetric signing keys")

func newKeySet(client *http.Client, baseURL string) *keySet {
	return &keySet{client: client, url: baseURL + "/auth/v1/.well-known/jwks.json", issuer: baseURL + "/auth/v1", now: time.Now}
}

type jwk struct {
	Kid string `json:"kid"`
	Kty string `json:"kty"`
	Alg string `json:"alg"`
	Crv string `json:"crv"`
	X   string `json:"x"`
	Y   string `json:"y"`
	N   string `json:"n"`
	E   string `json:"e"`
}

func decodeInt(value string) (*big.Int, error) {
	raw, err := base64.RawURLEncoding.DecodeString(value)
	return new(big.Int).SetBytes(raw), err
}

func (k jwk) publicKey() (crypto.PublicKey, bool) {
	switch {
	case k.Kty == "EC" && k.Crv == "P-256":
		x, errX := decodeInt(k.X)
		y, errY := decodeInt(k.Y)
		key := &ecdsa.PublicKey{Curve: elliptic.P256(), X: x, Y: y}
		if errX != nil || errY != nil || !key.Curve.IsOnCurve(x, y) {
			return nil, false
		}
		return key, true
	case k.Kty == "RSA":
		n, errN := decodeInt(k.N)
		e, errE := decodeInt(k.E)
		if errN != nil || errE != nil || n.BitLen() < 2048 || !e.IsInt64() || e.Int64() < 3 {
			return nil, false
		}
		return &rsa.PublicKey{N: n, E: int(e.Int64())}, true
	}
	return nil, false
}

// key returns the signing key for kid. Fresh keys are served without locking out other requests;
// fetches run outside the state lock, one at a time, at most every 30 seconds for unknown IDs and
// every 10 minutes otherwise. A failed refresh keeps serving the cached key.
func (s *keySet) key(ctx context.Context, kid string) (crypto.PublicKey, error) {
	s.mu.Lock()
	key, known := s.keys[kid]
	fresh := known && s.now().Sub(s.fetched) < 10*time.Minute
	s.mu.Unlock()
	if fresh {
		return key, nil
	}
	if known {
		if !s.fetching.TryLock() {
			return key, nil // another request is refreshing; the cached key is still valid
		}
	} else {
		s.fetching.Lock()
	}
	defer s.fetching.Unlock()

	s.mu.Lock()
	now := s.now()
	key, known = s.keys[kid]
	if known && now.Sub(s.fetched) < 10*time.Minute {
		s.mu.Unlock()
		return key, nil
	}
	if now.Sub(s.attempts) < 30*time.Second {
		empty := s.keys != nil && len(s.keys) == 0
		s.mu.Unlock()
		switch {
		case known:
			return key, nil
		case empty:
			return nil, errNoSigningKeys
		}
		return nil, errUnauthorized
	}
	s.attempts = now
	s.mu.Unlock()

	keys, err := s.fetch(ctx)
	s.mu.Lock()
	defer s.mu.Unlock()
	if err != nil && !errors.Is(err, errNoSigningKeys) {
		if known {
			return key, nil
		}
		return nil, err
	}
	s.keys, s.fetched = keys, now
	if len(s.keys) == 0 {
		return nil, errNoSigningKeys
	}
	if key, ok := s.keys[kid]; ok {
		return key, nil
	}
	return nil, errUnauthorized
}

func (s *keySet) fetch(ctx context.Context) (map[string]crypto.PublicKey, error) {
	request, err := http.NewRequestWithContext(ctx, http.MethodGet, s.url, nil)
	if err != nil {
		return nil, errAuthUnavailable
	}
	response, err := s.client.Do(request)
	if err != nil {
		return nil, errAuthUnavailable
	}
	defer response.Body.Close()
	if response.StatusCode == http.StatusNotFound {
		return map[string]crypto.PublicKey{}, errNoSigningKeys
	}
	var set struct{ Keys []jwk }
	if response.StatusCode != http.StatusOK || json.NewDecoder(io.LimitReader(response.Body, 1<<20)).Decode(&set) != nil {
		return nil, errAuthUnavailable
	}
	keys := map[string]crypto.PublicKey{}
	for _, item := range set.Keys {
		if key, ok := item.publicKey(); ok && item.Kid != "" {
			keys[item.Kid] = key
		}
	}
	return keys, nil
}

type accessClaims struct {
	Subject     string          `json:"sub"`
	Issuer      string          `json:"iss"`
	Audience    json.RawMessage `json:"aud"`
	Expires     int64           `json:"exp"`
	NotBefore   int64           `json:"nbf"`
	Role        string          `json:"role"`
	Email       string          `json:"email"`
	IsAnonymous bool            `json:"is_anonymous"`
	SessionID   string          `json:"session_id"`
}

func (c accessClaims) audienceIncludes(want string) bool {
	var one string
	if json.Unmarshal(c.Audience, &one) == nil {
		return one == want
	}
	var many []string
	return json.Unmarshal(c.Audience, &many) == nil && slices.Contains(many, want)
}

// verify checks an ES256 or RS256 access token. Other algorithms, including "none" and shared-secret
// HS256, are rejected.
func (s *keySet) verify(ctx context.Context, token string) (user, string, error) {
	parts := strings.Split(token, ".")
	if len(parts) != 3 {
		return user{}, "", errUnauthorized
	}
	var header struct{ Alg, Kid, Typ string }
	rawHeader, err := base64.RawURLEncoding.DecodeString(parts[0])
	if err != nil || json.Unmarshal(rawHeader, &header) != nil || header.Kid == "" {
		return user{}, "", errUnauthorized
	}
	if header.Alg != "ES256" && header.Alg != "RS256" {
		return user{}, "", errUnauthorized
	}
	key, err := s.key(ctx, header.Kid)
	if err != nil {
		return user{}, "", err
	}
	signature, err := base64.RawURLEncoding.DecodeString(parts[2])
	if err != nil {
		return user{}, "", errUnauthorized
	}
	digest := sha256.Sum256([]byte(parts[0] + "." + parts[1]))
	switch public := key.(type) {
	case *ecdsa.PublicKey:
		if header.Alg != "ES256" || len(signature) != 64 ||
			!ecdsa.Verify(public, digest[:], new(big.Int).SetBytes(signature[:32]), new(big.Int).SetBytes(signature[32:])) {
			return user{}, "", errUnauthorized
		}
	case *rsa.PublicKey:
		if header.Alg != "RS256" || rsa.VerifyPKCS1v15(public, crypto.SHA256, digest[:], signature) != nil {
			return user{}, "", errUnauthorized
		}
	default:
		return user{}, "", errUnauthorized
	}
	var claims accessClaims
	payload, err := base64.RawURLEncoding.DecodeString(parts[1])
	if err != nil || json.Unmarshal(payload, &claims) != nil {
		return user{}, "", errUnauthorized
	}
	now := s.now().Unix()
	const leeway = 30
	if claims.Issuer != s.issuer || !claims.audienceIncludes("authenticated") || claims.Role != "authenticated" ||
		claims.Expires == 0 || now > claims.Expires+leeway || (claims.NotBefore != 0 && now+leeway < claims.NotBefore) {
		return user{}, "", errUnauthorized
	}
	identity, err := upstreamUser{ID: claims.Subject, Email: claims.Email, IsAnonymous: claims.IsAnonymous}.identity()
	if err == nil && claims.SessionID != "" && !uuidPattern.MatchString(claims.SessionID) {
		return user{}, "", errUnauthorized
	}
	return identity, claims.SessionID, err
}
