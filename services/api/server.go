package main

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"log/slog"
	"net/http"
	"regexp"
	"strconv"
	"strings"
	"time"

	"github.com/jackc/pgx/v5/pgconn"
)

type storage interface {
	version(context.Context, string) (int64, error)
	feed(context.Context, string, int64, int64) (walletFeed, error)
	snapshot(context.Context, string) (wallet, error)
	apply(context.Context, string, mutation, int64) (wallet, error)
	cashOpening(context.Context, string, string, string) (int64, int64, error)
	accountBalanceAsOf(context.Context, string, string, string) (string, int64, int64, error)
	forecast(context.Context, string, forecastRequest) (forecastResult, error)
	reviewPaycheques(context.Context, string, string) (reviewResult, error)
	multiverse(context.Context, string, multiverseRequest) (multiverseResult, error)
	decide(context.Context, string, decisionRequest, []decisionOption) (decisionResult, error)
	replay(context.Context, string, replayRequest) (replayPage, error)
	pulse(context.Context, string, string) (pulseResult, error)
	blackBox(context.Context, string, recorderRequest) (recording, error)
	flightPlan(context.Context, string, string) (flightPlan, error)
	inbox(context.Context, string, string) (inboxResult, error)
	autopilot(context.Context, string, string, bool, string) (autopilotResult, error)
	export(context.Context, string) (int64, map[string]json.RawMessage, error)
	erase(context.Context, string) error
	ready(context.Context) error
}

type server struct {
	auth  authenticator
	store storage
}

func (s server) handler() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("GET /healthz", s.health)
	mux.HandleFunc("GET /readyz", s.ready)
	mux.HandleFunc("POST /v1/session", s.session)
	mux.HandleFunc("POST /v1/session/logout", func(w http.ResponseWriter, r *http.Request) {
		if err := s.auth.signOut(r.Context(), r.Header.Get("Authorization")); err != nil {
			writeAuthError(w, err)
			return
		}
		writeJSON(w, http.StatusOK, map[string]bool{"signedOut": true})
	})
	mux.HandleFunc("POST /v1/account", s.signUp)
	mux.HandleFunc("POST /v1/account/resend", s.emailOnly(s.auth.resend))
	mux.HandleFunc("POST /v1/account/recover", s.emailOnly(s.auth.recover))
	mux.HandleFunc("POST /v1/account/verify", s.verifyLink)
	mux.HandleFunc("POST /v1/account/password", s.authorized(s.changePassword))
	mux.HandleFunc("GET /v1/account/security", s.stepUp(s.security))
	mux.HandleFunc("POST /v1/account/reauthenticate", s.stepUp(s.reauthenticate))
	mux.HandleFunc("POST /v1/account/mfa/verify", s.stepUp(s.verifyFactor))
	mux.HandleFunc("POST /v1/account/mfa/enroll", s.authorized(s.enrollFactor))
	mux.HandleFunc("POST /v1/account/mfa/remove", s.authorized(s.removeFactor))
	mux.HandleFunc("POST /v1/account/sessions/revoke", s.stepUp(s.revokeSessions))
	mux.HandleFunc("GET /v1/account/export", s.authorized(s.exportAccount))
	mux.HandleFunc("POST /v1/account/delete", s.authorized(s.deleteAccount))
	mux.HandleFunc("GET /v1/me", s.stepUp(func(w http.ResponseWriter, _ *http.Request, identity user) {
		writeJSON(w, http.StatusOK, identity)
	}))
	mux.HandleFunc("GET /v1/wallet", s.authorized(s.snapshot))
	mux.HandleFunc("GET /v1/wallet/changes", s.authorized(s.changes))
	mux.HandleFunc("GET /v1/wallet/feed", s.authorized(s.walletFeed))
	mux.HandleFunc("POST /v1/wallet/mutations", s.authorized(s.mutate))
	mux.HandleFunc("POST /v1/scenarios/preview", s.authorized(s.scenarios))
	mux.HandleFunc("POST /v1/wallet/reconciliation/preview", s.authorized(s.reconcile))
	mux.HandleFunc("POST /v1/forecast", s.authorized(s.forecast))
	mux.HandleFunc("POST /v1/paycheques/review", s.authorized(s.reviewPaycheques))
	mux.HandleFunc("POST /v1/statements/parse", s.authorized(s.parseStatement))
	mux.HandleFunc("POST /v1/multiverse/evaluate", s.authorized(s.evaluateMultiverse))
	mux.HandleFunc("POST /v1/decisions/evaluate", s.authorized(s.evaluateDecision))
	mux.HandleFunc("POST /v1/replay", s.authorized(s.replay))
	mux.HandleFunc("POST /v1/pulse", s.authorized(s.pulse))
	mux.HandleFunc("POST /v1/black-box", s.authorized(s.blackBox))
	mux.HandleFunc("POST /v1/flight-plan", s.authorized(s.flightPlan))
	mux.HandleFunc("POST /v1/inbox", s.authorized(s.inbox))
	mux.HandleFunc("POST /v1/autopilot/run", s.authorized(s.runAutopilot))
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		started := time.Now()
		id := r.Header.Get("X-Request-ID")
		if !requestIDPattern.MatchString(id) {
			id = newRequestID()
		}
		w.Header().Set("X-Request-ID", id)
		w.Header().Set("Cache-Control", "no-store")
		w.Header().Set("X-Content-Type-Options", "nosniff")
		// Debug only, to verify a host's proxy chain before trusting it (BARYA_TRUSTED_PROXY_HOPS): it records addresses.
		slog.Debug("forwarding", "id", id, "peer", r.RemoteAddr, "forwardedFor", r.Header.Get("X-Forwarded-For"))
		recorder := &statusRecorder{ResponseWriter: w, status: http.StatusOK}
		mux.ServeHTTP(recorder, r)
		_, pattern := mux.Handler(r)
		// Route patterns only: paths and queries can carry cursors, and bodies carry financial data.
		slog.Info("request", "id", id, "route", pattern, "status", recorder.status, "ms", time.Since(started).Milliseconds())
	})
}

var requestIDPattern = regexp.MustCompile(`^[A-Za-z0-9-]{8,64}$`)

func newRequestID() string {
	var b [12]byte
	_, _ = rand.Read(b[:])
	return hex.EncodeToString(b[:])
}

type statusRecorder struct {
	http.ResponseWriter
	status int
}

func (r *statusRecorder) WriteHeader(status int) {
	r.status = status
	r.ResponseWriter.WriteHeader(status)
}

// ready reports whether this instance can serve traffic: storage reachable and the schema current.
func (s server) ready(w http.ResponseWriter, r *http.Request) {
	if err := s.store.ready(r.Context()); err != nil {
		writeProblem(w, http.StatusServiceUnavailable, "not_ready", "storage or schema is not ready")
		return
	}
	if s.auth.sessions != nil {
		// Exercise the session and authenticator checks without inspecting a real account.
		const probeID = "00000000-0000-0000-0000-000000000000"
		_, err := s.auth.sessions(r.Context(), probeID, probeID)
		if err == nil && s.auth.factorCheck != nil {
			_, err = s.auth.factorCheck(r.Context(), probeID)
		}
		if err != nil {
			writeProblem(w, http.StatusServiceUnavailable, "not_ready", "session storage is not ready")
			return
		}
	}
	writeJSON(w, http.StatusOK, map[string]string{"status": "ready"})
}

func writeJSON(w http.ResponseWriter, status int, body any) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(body)
}

func writeProblem(w http.ResponseWriter, status int, code, message string) {
	writeJSON(w, status, struct {
		Code    string `json:"code"`
		Message string `json:"message"`
	}{code, message})
}

func readJSON(w http.ResponseWriter, r *http.Request, target any, maxBytes int64) bool {
	if contentType, _, _ := strings.Cut(r.Header.Get("Content-Type"), ";"); !strings.EqualFold(strings.TrimSpace(contentType), "application/json") {
		writeProblem(w, http.StatusUnsupportedMediaType, "invalid_request", "send an application/json request")
		return false
	}
	r.Body = http.MaxBytesReader(w, r.Body, maxBytes)
	d := json.NewDecoder(r.Body)
	d.DisallowUnknownFields()
	if err := d.Decode(target); err != nil || d.Decode(new(json.RawMessage)) != io.EOF {
		writeProblem(w, http.StatusBadRequest, "invalid_request", "send one valid JSON object")
		return false
	}
	return true
}

func (s server) health(w http.ResponseWriter, r *http.Request) {
	if _, err := s.store.version(r.Context(), demoID); err != nil {
		logStoreError(err)
		writeProblem(w, http.StatusServiceUnavailable, "unavailable", "wallet storage is unavailable")
		return
	}
	writeJSON(w, http.StatusOK, map[string]string{"status": "ok"})
}

// authorized admits a verified session. An account with a verified second factor must have used it in this
// session; stepUp routes are the exceptions that let a session reach that level or sign out.
func (s server) authorized(next func(http.ResponseWriter, *http.Request, user)) http.HandlerFunc {
	return s.admit(next, true)
}

func (s server) stepUp(next func(http.ResponseWriter, *http.Request, user)) http.HandlerFunc {
	return s.admit(next, false)
}

func (s server) admit(next func(http.ResponseWriter, *http.Request, user), enforce bool) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		identity, err := s.auth.authenticate(r.Context(), r.Header.Get("Authorization"))
		if err != nil {
			writeAuthError(w, err)
			return
		}
		if enforce && identity.MFA == "required" {
			writeProblem(w, http.StatusForbidden, "mfa_required", "Enter the code from your authenticator app to continue.")
			return
		}
		next(w, r, identity)
	}
}

func writeAuthError(w http.ResponseWriter, err error) {
	switch {
	case errors.Is(err, errUnconfirmed):
		writeProblem(w, http.StatusForbidden, "email_not_confirmed", "Confirm your email address to finish signing in. We can send the link again.")
	case errors.Is(err, errUnauthorized):
		w.Header().Set("WWW-Authenticate", "Bearer")
		writeProblem(w, http.StatusUnauthorized, "unauthorized", "sign in again to continue")
	case errors.Is(err, errAuthLimited):
		writeProblem(w, http.StatusTooManyRequests, "rate_limited", "try signing in again later")
	default:
		writeProblem(w, http.StatusServiceUnavailable, "auth_unavailable", "authentication is temporarily unavailable")
	}
}

func (s server) session(w http.ResponseWriter, r *http.Request) {
	var input sessionRequest
	if !readJSON(w, r, &input, 16<<10) {
		return
	}
	input.Email = strings.TrimSpace(input.Email)
	if input.RefreshToken != "" {
		if input.Email != "" || input.Password != "" || len(input.RefreshToken) > 8192 {
			writeProblem(w, http.StatusBadRequest, "invalid_request", "supply either sign-in credentials or a refresh token")
			return
		}
	} else if input.Email == "" || len(input.Email) > 254 || input.Password == "" || len(input.Password) > 1024 {
		writeProblem(w, http.StatusBadRequest, "invalid_request", "supply a valid email and password")
		return
	}
	result, err := s.auth.exchange(r.Context(), input, s.auth.address.of(r))
	if err != nil {
		writeAuthError(w, err)
		return
	}
	writeJSON(w, http.StatusOK, result)
}

func (s server) snapshot(w http.ResponseWriter, r *http.Request, identity user) {
	result, err := s.store.snapshot(r.Context(), identity.ID)
	if err != nil {
		writeStoreError(w, err)
		return
	}
	writeJSON(w, http.StatusOK, result)
}

func (s server) changes(w http.ResponseWriter, r *http.Request, identity user) {
	after, err := strconv.ParseInt(r.URL.Query().Get("after"), 10, 64)
	if err != nil || after < 0 || after > maxVersion {
		writeProblem(w, http.StatusBadRequest, "invalid_request", "supply a valid after cursor")
		return
	}
	version, err := s.store.version(r.Context(), identity.ID)
	if err != nil {
		writeStoreError(w, err)
		return
	}
	writeJSON(w, http.StatusOK, struct {
		Version int64 `json:"version"`
		Changed bool  `json:"changed"`
	}{version, version != after})
}

func (s server) mutate(w http.ResponseWriter, r *http.Request, identity user) {
	var input mutation
	if !readJSON(w, r, &input, 64<<10) {
		return
	}
	amount, err := input.validate()
	if err != nil {
		writeProblem(w, http.StatusBadRequest, "invalid_request", err.Error())
		return
	}
	result, err := s.store.apply(r.Context(), identity.ID, input, amount)
	if err != nil {
		writeStoreError(w, err)
		return
	}
	writeJSON(w, http.StatusOK, result)
}

func writeStoreError(w http.ResponseWriter, err error) {
	var invalidPlan planError
	switch {
	case errors.As(err, &invalidPlan):
		writeProblem(w, http.StatusBadRequest, "invalid_request", invalidPlan.Error())
	case errors.Is(err, errVersionConflict):
		writeProblem(w, http.StatusConflict, "version_conflict", "the wallet changed, review it before retrying")
	case errors.Is(err, errKeyConflict):
		writeProblem(w, http.StatusConflict, "idempotency_conflict", "this mutation ID already belongs to another request")
	case errors.Is(err, errAlreadyReversed):
		writeProblem(w, http.StatusConflict, "already_reversed", "the journal entry has already been reversed")
	case errors.Is(err, errNotFound):
		writeProblem(w, http.StatusNotFound, "not_found", "the wallet record is unavailable")
	case errors.Is(err, errCurrency):
		writeProblem(w, http.StatusBadRequest, "invalid_request", "the account currencies must match")
	case errors.Is(err, errReversalDate):
		writeProblem(w, http.StatusBadRequest, "invalid_request", "the reversal date cannot precede the original entry")
	default:
		logStoreError(err)
		writeProblem(w, http.StatusServiceUnavailable, "unavailable", "wallet storage is temporarily unavailable")
	}
}

func logStoreError(err error) {
	var sqlError *pgconn.PgError
	if errors.As(err, &sqlError) {
		slog.Error("wallet storage request failed", "sqlstate", sqlError.Code)
		return
	}
	slog.Error("wallet storage request failed")
}
