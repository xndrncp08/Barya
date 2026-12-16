package main

import (
	"cmp"
	"context"
	"errors"
	"log/slog"
	"net"
	"net/http"
	"os"
	"os/signal"
	"strconv"
	"syscall"
	"time"
	_ "time/tzdata" // pay periods use IANA zones even in minimal images

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
)

func main() {
	if err := run(); err != nil {
		slog.Error("Barya API stopped", "message", err.Error())
		os.Exit(1)
	}
}

func run() error {
	// JSON logs for hosted platforms. Messages never include tokens, emails, amounts or descriptions.
	level := slog.LevelInfo
	if os.Getenv("BARYA_LOG_LEVEL") == "debug" {
		level = slog.LevelDebug
	}
	slog.SetDefault(slog.New(slog.NewJSONHandler(os.Stdout, &slog.HandlerOptions{Level: level})))
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()

	auth, err := newAuthenticator(os.Getenv("SUPABASE_URL"), os.Getenv("SUPABASE_PUBLISHABLE_KEY"), os.Getenv("BARYA_DEMO_TOKEN"))
	if err != nil {
		return err
	}
	hops, err := strconv.Atoi(cmp.Or(os.Getenv("BARYA_TRUSTED_PROXY_HOPS"), "0"))
	if err != nil {
		return errors.New("invalid BARYA_TRUSTED_PROXY_HOPS")
	}
	checkMode := os.Getenv("BARYA_SESSION_CHECK")
	if checkMode != "" && checkMode != "supabase" {
		return errors.New("BARYA_SESSION_CHECK must be unset or supabase")
	}
	if checkMode == "supabase" && (os.Getenv("BARYA_AUTH_VERIFY") == "user" || auth.demoKey != "") {
		return errors.New("Supabase session checks require asymmetric token verification")
	}
	auth, err = auth.hosting(os.Getenv("SUPABASE_SECRET_KEY"), os.Getenv("BARYA_PROXY_SECRET"), hops,
		os.Getenv("BARYA_AUTH_VERIFY") != "user")
	if err != nil {
		return err
	}
	if auth.webURL, err = webOrigin(os.Getenv("BARYA_WEB_URL")); err != nil {
		return err
	}
	if err := auth.address.configurePeers(os.Getenv("BARYA_TRUSTED_PROXY_CIDRS")); err != nil {
		return err
	}
	databaseURL := os.Getenv("DATABASE_URL")
	if databaseURL == "" {
		return errors.New("set DATABASE_URL to the dedicated runtime login")
	}
	config, err := pgxpool.ParseConfig(databaseURL)
	if err != nil {
		return errors.New("invalid database configuration")
	}
	// The transaction is the only place tenant identity is attached to a connection.
	config.ConnConfig.DefaultQueryExecMode = pgx.QueryExecModeExec
	pool, err := pgxpool.NewWithConfig(ctx, config)
	if err != nil {
		return errors.New("database connection configuration failed")
	}
	defer pool.Close()

	host := os.Getenv("BARYA_LISTEN_HOST")
	if host == "" {
		if auth.demoKey != "" {
			host = "127.0.0.1"
		} else {
			host = "0.0.0.0"
		}
	}
	port := os.Getenv("PORT")
	if port == "" {
		port = "8080"
	}
	auth = auth.shared(pool, checkMode == "supabase")
	handler := server{auth: auth, store: walletStore{pool: pool}}.handler()
	httpServer := &http.Server{
		Addr:              net.JoinHostPort(host, port),
		Handler:           http.TimeoutHandler(handler, 12*time.Second, "request timed out"),
		ReadHeaderTimeout: 5 * time.Second,
		ReadTimeout:       10 * time.Second,
		WriteTimeout:      15 * time.Second,
		IdleTimeout:       60 * time.Second,
		MaxHeaderBytes:    16 << 10,
	}
	listener, err := net.Listen("tcp", httpServer.Addr)
	if err != nil {
		return errors.New("could not bind the configured address")
	}
	slog.Info("Barya API listening", "address", listener.Addr().String(), "demo", auth.demoKey != "")
	result := make(chan error, 1)
	go func() { result <- httpServer.Serve(listener) }()
	select {
	case err = <-result:
		if errors.Is(err, http.ErrServerClosed) {
			return nil
		}
		return errors.New("HTTP service stopped unexpectedly")
	case <-ctx.Done():
		shutdown, cancel := context.WithTimeout(context.Background(), 15*time.Second)
		defer cancel()
		return httpServer.Shutdown(shutdown)
	}
}
