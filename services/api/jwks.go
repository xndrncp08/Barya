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

// key returns the signing key for kid, refreshing the set at most every 30 seconds for unknown IDs
// and every 10 minutes otherwise, so rotated keys are picked up without letting tokens force fetches.
func (s *keySet) key(ctx context.Context, kid string) (crypto.PublicKey, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	now := s.now()
	if key, ok := s.keys[kid]; ok && now.Sub(s.fetched) < 10*time.Minute {
		return key, nil
	}
	if now.Sub(s.attempts) < 30*time.Second {
		if key, ok := s.keys[kid]; ok {
			return key, nil
		}
		if s.keys != nil && len(s.keys) == 0 {
			return nil, errNoSigningKeys
		}
		return nil, errUnauthorized
	}
	s.attempts = now
	request, err := http.NewRequestWithContext(ctx, http.MethodGet, s.url, nil)
	if err != nil {
		return nil, errAuthUnavailable
	}
	response, err := s.client.Do(request)
	if err != nil {
		return nil, errAuthUnavailable
	}
	defer response.Body.Close()
	var set struct{ Keys []jwk }
	if response.StatusCode == http.StatusNotFound {
		s.keys = map[string]crypto.PublicKey{}
		return nil, errNoSigningKeys
	}
	if response.StatusCode != http.StatusOK || json.NewDecoder(io.LimitReader(response.Body, 1<<20)).Decode(&set) != nil {
		return nil, errAuthUnavailable
	}
	s.keys, s.fetched = map[string]crypto.PublicKey{}, now
	for _, item := range set.Keys {
		if key, ok := item.publicKey(); ok && item.Kid != "" {
			s.keys[item.Kid] = key
		}
	}
	if len(s.keys) == 0 {
		return nil, errNoSigningKeys
	}
	if key, ok := s.keys[kid]; ok {
		return key, nil
	}
	return nil, errUnauthorized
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
func (s *keySet) verify(ctx context.Context, token string) (user, error) {
	parts := strings.Split(token, ".")
	if len(parts) != 3 {
		return user{}, errUnauthorized
	}
	var header struct{ Alg, Kid, Typ string }
	rawHeader, err := base64.RawURLEncoding.DecodeString(parts[0])
	if err != nil || json.Unmarshal(rawHeader, &header) != nil || header.Kid == "" {
		return user{}, errUnauthorized
	}
	if header.Alg != "ES256" && header.Alg != "RS256" {
		return user{}, errUnauthorized
	}
	key, err := s.key(ctx, header.Kid)
	if err != nil {
		return user{}, err
	}
	signature, err := base64.RawURLEncoding.DecodeString(parts[2])
	if err != nil {
		return user{}, errUnauthorized
	}
	digest := sha256.Sum256([]byte(parts[0] + "." + parts[1]))
	switch public := key.(type) {
	case *ecdsa.PublicKey:
		if header.Alg != "ES256" || len(signature) != 64 ||
			!ecdsa.Verify(public, digest[:], new(big.Int).SetBytes(signature[:32]), new(big.Int).SetBytes(signature[32:])) {
			return user{}, errUnauthorized
		}
	case *rsa.PublicKey:
		if header.Alg != "RS256" || rsa.VerifyPKCS1v15(public, crypto.SHA256, digest[:], signature) != nil {
			return user{}, errUnauthorized
		}
	default:
		return user{}, errUnauthorized
	}
	var claims accessClaims
	payload, err := base64.RawURLEncoding.DecodeString(parts[1])
	if err != nil || json.Unmarshal(payload, &claims) != nil {
		return user{}, errUnauthorized
	}
	now := s.now().Unix()
	const leeway = 30
	if claims.Issuer != s.issuer || !claims.audienceIncludes("authenticated") || claims.Role != "authenticated" ||
		claims.Expires == 0 || now > claims.Expires+leeway || (claims.NotBefore != 0 && now+leeway < claims.NotBefore) {
		return user{}, errUnauthorized
	}
	return upstreamUser{ID: claims.Subject, Email: claims.Email, IsAnonymous: claims.IsAnonymous}.identity()
}
