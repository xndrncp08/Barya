package main

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"errors"
	"log/slog"
	"net/url"
	"strings"
	"sync"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
)

// recoveryGrantLifetime matches Supabase's email link lifetime (otp_expiry), so a grant never outlives its link.
const recoveryGrantLifetime = time.Hour

// recoveryGrants records that Barya sent a password reset to an address. Supabase's default links sign in with the
// same method as every other email link, so a session alone cannot show it came from a reset. The grant travels in
// the reset link's return address and is redeemed once, for that address, before the session may set a password.
// Only digests are stored: no grant or email address can be read back.
type recoveryGrants interface {
	issue(ctx context.Context, grant, email []byte, lifetime time.Duration) error
	redeem(ctx context.Context, grant, email []byte) (bool, error)
}

func grantDigest(grant string) []byte {
	sum := sha256.Sum256([]byte("recovery-grant\n" + grant))
	return sum[:]
}

func addressDigest(email string) []byte {
	sum := sha256.Sum256([]byte("recovery-address\n" + strings.ToLower(strings.TrimSpace(email))))
	return sum[:]
}

// recoveryLink issues a grant for the address and returns the page the reset link should return to.
func (a authenticator) recoveryLink(ctx context.Context, email string) (string, error) {
	if a.webURL == "" || a.grants == nil {
		return "", nil
	}
	raw := make([]byte, 32)
	if _, err := rand.Read(raw); err != nil {
		return "", err
	}
	grant := base64.RawURLEncoding.EncodeToString(raw)
	if err := a.grants.issue(ctx, grantDigest(grant), addressDigest(email), recoveryGrantLifetime); err != nil {
		return "", err
	}
	return a.webURL + "/auth/confirm?" + url.Values{"grant": {grant}}.Encode(), nil
}

// redeemRecovery spends the grant if it was issued for this address and has not expired or been used.
func (a authenticator) redeemRecovery(ctx context.Context, grant, email string) (bool, error) {
	if grant == "" || len(grant) > 128 || email == "" || a.grants == nil {
		return false, nil
	}
	return a.grants.redeem(ctx, grantDigest(grant), addressDigest(email))
}

// webOrigin validates BARYA_WEB_URL: the origin of the web app that completes email links.
func webOrigin(raw string) (string, error) {
	if raw == "" {
		return "", nil
	}
	parsed, err := url.Parse(raw)
	local := parsed != nil && (parsed.Hostname() == "127.0.0.1" || parsed.Hostname() == "localhost")
	if err != nil || parsed.Host == "" || parsed.User != nil || parsed.RawQuery != "" || parsed.Fragment != "" ||
		strings.Trim(parsed.Path, "/") != "" || !(parsed.Scheme == "https" || parsed.Scheme == "http" && local) {
		return "", errors.New("BARYA_WEB_URL must be an https origin, such as https://barya.example")
	}
	return parsed.Scheme + "://" + parsed.Host, nil
}

type memoryGrant struct {
	email   string
	expires time.Time
}

// memoryGrants keeps grants for a single API instance; hosted instances share them through PostgreSQL.
type memoryGrants struct {
	mu     sync.Mutex
	now    func() time.Time
	grants map[string]memoryGrant
}

func newMemoryGrants(now func() time.Time) *memoryGrants {
	return &memoryGrants{now: now, grants: map[string]memoryGrant{}}
}

func (m *memoryGrants) issue(_ context.Context, grant, email []byte, lifetime time.Duration) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	// Earlier grants stay: Supabase sends at most one email a minute, so the link a person holds may be older.
	for key, held := range m.grants {
		if !m.now().Before(held.expires) {
			delete(m.grants, key)
		}
	}
	m.grants[string(grant)] = memoryGrant{email: string(email), expires: m.now().Add(lifetime)}
	return nil
}

func (m *memoryGrants) redeem(_ context.Context, grant, email []byte) (bool, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	held, ok := m.grants[string(grant)]
	if !ok || held.email != string(email) || !m.now().Before(held.expires) {
		return false, nil
	}
	// One reset spends every grant the address holds.
	for key, other := range m.grants {
		if other.email == held.email {
			delete(m.grants, key)
		}
	}
	return true, nil
}

type sharedGrants struct{ pool *pgxpool.Pool }

func (s sharedGrants) issue(ctx context.Context, grant, email []byte, lifetime time.Duration) error {
	return s.within(ctx, func(tx pgx.Tx) error {
		_, err := tx.Exec(ctx, "select barya.issue_recovery_grant($1, $2, $3)", grant, email, int(lifetime.Seconds()))
		return err
	})
}

func (s sharedGrants) redeem(ctx context.Context, grant, email []byte) (bool, error) {
	var redeemed bool
	err := s.within(ctx, func(tx pgx.Tx) error {
		return tx.QueryRow(ctx, "select barya.redeem_recovery_grant($1, $2)", grant, email).Scan(&redeemed)
	})
	return redeemed, err
}

func (s sharedGrants) within(ctx context.Context, work func(pgx.Tx) error) error {
	err := pgx.BeginFunc(ctx, s.pool, func(tx pgx.Tx) error {
		if _, err := tx.Exec(ctx, "set local role barya_api"); err != nil {
			return err
		}
		return work(tx)
	})
	if err != nil {
		slog.Warn("recovery grants unavailable")
		return errAuthUnavailable
	}
	return nil
}
