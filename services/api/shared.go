package main

import (
	"context"
	"crypto/sha256"
	"log/slog"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
)

// rateLimiter takes one token for a key. Shared limits live in PostgreSQL so every API instance
// enforces the same budget. Storage errors suspend token grants until the budget is available.
type rateLimiter interface {
	take(ctx context.Context, key string) error
}

func (l *limiter) take(_ context.Context, key string) error {
	if !l.allow(key) {
		return errAuthLimited
	}
	return nil
}

type sharedLimiter struct {
	pool     *pgxpool.Pool
	name     string
	capacity int
	period   time.Duration
}

func newSharedLimiter(pool *pgxpool.Pool, name string, capacity int, period time.Duration) *sharedLimiter {
	return &sharedLimiter{pool: pool, name: name, capacity: capacity, period: period}
}

func (s *sharedLimiter) take(ctx context.Context, key string) error {
	// Keys are digested so no email address or IP address is stored.
	digest := sha256.Sum256([]byte(s.name + "\n" + key))
	var allowed bool
	err := pgx.BeginFunc(ctx, s.pool, func(tx pgx.Tx) error {
		if _, err := tx.Exec(ctx, "set local role barya_api"); err != nil {
			return err
		}
		return tx.QueryRow(ctx, "select barya.take_token($1, $2, $3)", digest[:], s.capacity, int(s.period.Seconds())).Scan(&allowed)
	})
	if err != nil {
		slog.Warn("shared rate limit unavailable", "limit", s.name)
		return errAuthUnavailable
	}
	if !allowed {
		return errAuthLimited
	}
	return nil
}

// sessionChecker reports whether a Supabase session is still active, so a signed-out or revoked
// session stops working before its access token expires.
type sessionChecker func(ctx context.Context, userID, sessionID string) (bool, error)

// supabaseSessions reads auth.sessions with the runtime login's own grant (see supabase/README.md).
func supabaseSessions(pool *pgxpool.Pool) sessionChecker {
	return func(ctx context.Context, userID, sessionID string) (bool, error) {
		var active bool
		err := pool.QueryRow(ctx, `select exists (select 1 from auth.sessions where id = $1::uuid and user_id = $2::uuid
			and (not_after is null or not_after > now()))`, sessionID, userID).Scan(&active)
		return active, err
	}
}

// supabaseFactors reads verified factors from auth.mfa_factors with the runtime login's grant (see supabase/README.md).
func supabaseFactors(pool *pgxpool.Pool) func(ctx context.Context, userID string) (bool, error) {
	return func(ctx context.Context, userID string) (bool, error) {
		var found bool
		err := pool.QueryRow(ctx, `select exists (select 1 from auth.mfa_factors where user_id = $1::uuid and status = 'verified')`, userID).Scan(&found)
		return found, err
	}
}

// shared replaces the in-memory limiters with PostgreSQL-backed ones and, when enabled, checks
// sessions on every request.
func (a authenticator) shared(pool *pgxpool.Pool, checkSessions bool) authenticator {
	if a.demoKey != "" || a.signIns == nil {
		return a
	}
	a.signIns = newSharedLimiter(pool, "sign-in", 10, 5*time.Minute)
	a.accounts = newSharedLimiter(pool, "account", 5, 5*time.Minute)
	a.targets = newSharedLimiter(pool, "email", 30, 5*time.Minute)
	a.refreshes = newSharedLimiter(pool, "refresh", 30, 5*time.Minute)
	a.senders = newSharedLimiter(pool, "email-sender", 20, 15*time.Minute)
	a.emails = newSharedLimiter(pool, "email-recipient", 5, 15*time.Minute)
	a.verifications = newSharedLimiter(pool, "email-link", 20, 5*time.Minute)
	if checkSessions {
		a.sessions = supabaseSessions(pool)
		a.factorCheck = supabaseFactors(pool)
	}
	a.codes = newSharedLimiter(pool, "mfa-code", 10, 5*time.Minute)
	return a
}
