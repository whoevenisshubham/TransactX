package app

import (
	"context"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/google/uuid"
	"github.com/transactx/backend/internal/bank"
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
