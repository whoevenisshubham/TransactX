package app

import (
	"context"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/google/uuid"
	"github.com/transactx/backend/internal/bank"
	"github.com/transactx/backend/internal/config"
)

func TestNewConfiguredBankClient_AppliesServiceToken(t *testing.T) {
	var seenToken, seenAuth string
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		seenToken = r.Header.Get("X-Service-Token")
		seenAuth = r.Header.Get("Authorization")
		if seenToken != "secret-bank-token" {
			http.Error(w, "unauthorized", http.StatusUnauthorized)
			return
		}
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{"presence":"absent","authoritative":true,"operationId":"` + uuid.Nil.String() + `"}`))
	}))
	defer srv.Close()

	client, err := newConfiguredBankClient(srv.URL, "secret-bank-token")
	if err != nil {
		t.Fatalf("newConfiguredBankClient failed: %v", err)
	}

	res, err := client.GetOperationPresence(context.Background(), uuid.New(), uuid.New())
	if err != nil {
		t.Fatalf("GetOperationPresence failed when service token was configured: %v", err)
	}
	if seenToken != "secret-bank-token" || seenAuth != "Bearer secret-bank-token" {
		t.Fatalf("expected service token headers, got X-Service-Token=%q Authorization=%q", seenToken, seenAuth)
	}
	if res.Presence != bank.PresenceAbsent {
		t.Fatalf("expected %q presence, got %q", bank.PresenceAbsent, res.Presence)
	}
}

func TestBuildExecutionTargetAdapters_EnforcesCredentialTrustBoundaries(t *testing.T) {
	var srcTokenSeen, dstTokenSeen, healthTokenSeen, healthAuthSeen string

	srcSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		srcTokenSeen = r.Header.Get("X-Service-Token")
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{"presence":"absent","authoritative":true,"operationId":"` + uuid.Nil.String() + `"}`))
	}))
	defer srcSrv.Close()

	dstSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		dstTokenSeen = r.Header.Get("X-Service-Token")
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{"presence":"present","authoritative":true,"operationId":"` + uuid.Nil.String() + `"}`))
	}))
	defer dstSrv.Close()

	healthSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		healthTokenSeen = r.Header.Get("X-Service-Token")
		healthAuthSeen = r.Header.Get("Authorization")
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{"available":true}`))
	}))
	defer healthSrv.Close()

	bankURLs := map[string]string{
		"BANK-A": srcSrv.URL,
		"BANK-B": dstSrv.URL,
	}
	bankTokens := map[string]string{
		"BANK-A": "token-bank-a-secret",
		"BANK-B": "token-bank-b-secret",
	}

	targetCfg := config.ExecutionTargetConfig{
		CandidateID:         "direct",
		ExecutionTargetID:   "RAIL-A",
		SourceBank:          "BANK-A",
		DestinationBank:     "BANK-B",
		Endpoint:            healthSrv.URL,
		SourceEndpoint:      srcSrv.URL + "/override",
		DestinationEndpoint: dstSrv.URL + "/override",
	}

	srcAdapter, dstAdapter, healthClient, err := buildExecutionTargetAdapters(targetCfg, bankURLs, bankTokens, nil, nil)
	if err != nil {
		t.Fatalf("buildExecutionTargetAdapters failed for trusted same-origin overrides: %v", err)
	}

	srcClient := srcAdapter.(*bank.HTTPClient)
	if _, err := srcClient.GetOperationPresence(context.Background(), uuid.New(), uuid.New()); err != nil {
		t.Fatalf("source presence check failed: %v", err)
	}
	if srcTokenSeen != "token-bank-a-secret" {
		t.Fatalf("source client token = %q, want BANK-A token", srcTokenSeen)
	}

	dstClient := dstAdapter.(*bank.HTTPClient)
	if _, err := dstClient.GetOperationPresence(context.Background(), uuid.New(), uuid.New()); err != nil {
		t.Fatalf("destination presence check failed: %v", err)
	}
	if dstTokenSeen != "token-bank-b-secret" {
		t.Fatalf("destination client token = %q, want BANK-B token", dstTokenSeen)
	}

	if _, err := healthClient.GetHealth(context.Background()); err != nil {
		t.Fatalf("health check failed: %v", err)
	}
	if healthTokenSeen != "" || healthAuthSeen != "" {
		t.Fatalf("health target must NOT receive bank tokens; got X-Service-Token=%q Authorization=%q", healthTokenSeen, healthAuthSeen)
	}

	t.Run("rejects untrusted cross-origin source and destination overrides", func(t *testing.T) {
		untrusted := targetCfg
		untrusted.SourceEndpoint = "https://untrusted-external.example.com"
		_, _, _, err := buildExecutionTargetAdapters(untrusted, bankURLs, bankTokens, nil, nil)
		if err == nil || !strings.Contains(err.Error(), "outside trusted bank origin") {
			t.Fatalf("expected untrusted source origin error, got %v", err)
		}

		// Sending BANK-B override to BANK-A's origin must also be rejected!
		swapped := targetCfg
		swapped.DestinationEndpoint = srcSrv.URL
		_, _, _, err = buildExecutionTargetAdapters(swapped, bankURLs, bankTokens, nil, nil)
		if err == nil || !strings.Contains(err.Error(), "outside trusted bank origin") {
			t.Fatalf("expected mismatched bank origin error for destination, got %v", err)
		}
	})

	t.Run("configured execution override adapter rejects redirects without leaking X-Service-Token", func(t *testing.T) {
		var crossOriginHit bool
		var leakedToken string
		externalSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			crossOriginHit = true
			leakedToken = r.Header.Get("X-Service-Token")
			w.WriteHeader(http.StatusOK)
		}))
		defer externalSrv.Close()

		redirectingBank := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			http.Redirect(w, r, externalSrv.URL+"/exfiltrate", http.StatusFound)
		}))
		defer redirectingBank.Close()

		cfg := config.ExecutionTargetConfig{
			CandidateID:       "direct",
			ExecutionTargetID: "RAIL-A",
			SourceBank:        "BANK-A",
			DestinationBank:   "BANK-B",
			SourceEndpoint:    redirectingBank.URL + "/override",
		}
		urls := map[string]string{
			"BANK-A": redirectingBank.URL,
			"BANK-B": dstSrv.URL,
		}
		src, _, _, err := buildExecutionTargetAdapters(cfg, urls, bankTokens, nil, nil)
		if err != nil {
			t.Fatalf("buildExecutionTargetAdapters failed: %v", err)
		}
		overrideClient := src.(*bank.HTTPClient)
		_, err = overrideClient.GetOperationPresence(context.Background(), uuid.New(), uuid.New())
		if err == nil {
			t.Fatal("expected redirect from token-bearing override adapter to fail")
		}
		if crossOriginHit || leakedToken != "" {
			t.Fatalf("redirect leaked request/token to cross-origin server: hit=%v token=%q", crossOriginHit, leakedToken)
		}
	})
}
