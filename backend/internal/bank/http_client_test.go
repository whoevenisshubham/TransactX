package bank_test

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/google/uuid"

	"github.com/transactx/backend/internal/bank"
)

func TestHTTPClientPreservesOperationIdentity(t *testing.T) {
	operationID := uuid.New()
	paymentID := uuid.New()
	var received bank.HoldFundsRequest
	server := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		if request.URL.Path != "/v1/holds" {
			t.Fatalf("path = %s", request.URL.Path)
		}
		if err := json.NewDecoder(request.Body).Decode(&received); err != nil {
			t.Fatal(err)
		}
		writer.Header().Set("Content-Type", "application/json")
		_, _ = writer.Write([]byte(`{"paymentID":"` + paymentID.String() + `","operationID":"` + operationID.String() + `","status":"SUCCEEDED","holdID":"` + operationID.String() + `"}`))
	}))
	defer server.Close()

	client, err := bank.NewHTTPClient(server.URL, server.Client())
	if err != nil {
		t.Fatal(err)
	}
	result, err := client.HoldFunds(context.Background(), bank.HoldFundsRequest{OperationRequest: bank.OperationRequest{
		PaymentID: paymentID, OperationID: operationID, IdempotencyKey: "hold-1", AccountID: uuid.New(), AmountPaise: 100, Currency: "INR",
	}})
	if err != nil {
		t.Fatal(err)
	}
	if received.OperationID != operationID || received.PaymentID != paymentID || result.OperationID != operationID || result.HoldID != operationID {
		t.Fatalf("identity was not preserved: received=%+v result=%+v", received, result)
	}
}

func TestHTTPClientMapsUnavailableBankError(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		writer.WriteHeader(http.StatusServiceUnavailable)
		_, _ = writer.Write([]byte(`{"error":"bank unavailable"}`))
	}))
	defer server.Close()
	client, err := bank.NewHTTPClient(server.URL, server.Client())
	if err != nil {
		t.Fatal(err)
	}
	_, err = client.GetHealth(context.Background())
	var adapterErr *bank.AdapterError
	if !errors.As(err, &adapterErr) || adapterErr.Code != bank.ErrCodeBankUnavailable || !strings.Contains(adapterErr.Message, "bank unavailable") {
		t.Fatalf("error = %v, want typed unavailable error", err)
	}
}

func TestHTTPClientRedirectPolicy(t *testing.T) {
	const secretToken = "super-secret-bank-token-never-leak"

	t.Run("authenticated client blocks same-origin redirects without exposing token", func(t *testing.T) {
		var redirectedHit bool
		srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			if strings.HasPrefix(r.URL.Path, "/internal/operations/") {
				http.Redirect(w, r, "/v1/redirected", http.StatusTemporaryRedirect)
				return
			}
			redirectedHit = true
			w.WriteHeader(http.StatusOK)
		}))
		defer srv.Close()

		client, err := bank.NewHTTPClient(srv.URL, srv.Client())
		if err != nil {
			t.Fatal(err)
		}
		client.SetServiceToken(secretToken)

		_, err = client.GetOperationPresence(context.Background(), uuid.New(), uuid.New())
		if err == nil {
			t.Fatal("expected redirect error for authenticated bank request")
		}
		if redirectedHit {
			t.Fatal("redirect target was contacted despite no-redirect policy")
		}
		if strings.Contains(err.Error(), secretToken) {
			t.Fatal("error message leaked service token")
		}
	})

	t.Run("authenticated client blocks cross-origin redirects and never forwards X-Service-Token", func(t *testing.T) {
		var externalHit bool
		var leakedToken, leakedAuth string
		externalSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			externalHit = true
			leakedToken = r.Header.Get("X-Service-Token")
			leakedAuth = r.Header.Get("Authorization")
			w.WriteHeader(http.StatusOK)
		}))
		defer externalSrv.Close()

		bankSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			http.Redirect(w, r, externalSrv.URL+"/steal", http.StatusFound)
		}))
		defer bankSrv.Close()

		client, err := bank.NewHTTPClient(bankSrv.URL, bankSrv.Client())
		if err != nil {
			t.Fatal(err)
		}
		client.SetServiceToken(secretToken)

		_, err = client.GetOperationPresence(context.Background(), uuid.New(), uuid.New())
		if err == nil {
			t.Fatal("expected cross-origin redirect to be rejected")
		}
		if externalHit || leakedToken != "" || leakedAuth != "" {
			t.Fatalf("cross-origin server hit=%v token=%q auth=%q", externalHit, leakedToken, leakedAuth)
		}
		if strings.Contains(err.Error(), secretToken) {
			t.Fatal("error message leaked service token")
		}
	})

	t.Run("authenticated client blocks HTTPS to HTTP downgrade redirect", func(t *testing.T) {
		var httpDowngradeHit bool
		var leakedToken string
		plainHTTP := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			httpDowngradeHit = true
			leakedToken = r.Header.Get("X-Service-Token")
			w.WriteHeader(http.StatusOK)
		}))
		defer plainHTTP.Close()

		tlsBank := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			http.Redirect(w, r, plainHTTP.URL+"/downgraded", http.StatusFound)
		}))
		defer tlsBank.Close()

		client, err := bank.NewHTTPClient(tlsBank.URL, tlsBank.Client())
		if err != nil {
			t.Fatal(err)
		}
		client.SetServiceToken(secretToken)

		_, err = client.GetOperationPresence(context.Background(), uuid.New(), uuid.New())
		if err == nil {
			t.Fatal("expected HTTPS->HTTP redirect downgrade to be rejected")
		}
		if httpDowngradeHit || leakedToken != "" {
			t.Fatalf("downgraded HTTP endpoint hit=%v token=%q", httpDowngradeHit, leakedToken)
		}
	})

	t.Run("unauthenticated health request retains redirect behavior and authenticated non-redirect presence still works", func(t *testing.T) {
		healthSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			if r.URL.Path == "/health" {
				http.Redirect(w, r, "/health-final", http.StatusFound)
				return
			}
			if r.URL.Path == "/health-final" {
				w.Header().Set("Content-Type", "application/json")
				_, _ = w.Write([]byte(`{"available":true}`))
				return
			}
			if r.Header.Get("X-Service-Token") != secretToken {
				http.Error(w, "unauthorized", http.StatusUnauthorized)
				return
			}
			w.Header().Set("Content-Type", "application/json")
			_, _ = w.Write([]byte(`{"presence":"present","authoritative":true,"operationId":"` + uuid.Nil.String() + `"}`))
		}))
		defer healthSrv.Close()

		healthClient, err := bank.NewHTTPClient(healthSrv.URL, healthSrv.Client())
		if err != nil {
			t.Fatal(err)
		}
		h, err := healthClient.GetHealth(context.Background())
		if err != nil || !h.Available {
			t.Fatalf("unauthenticated GetHealth failed on redirect: h=%+v err=%v", h, err)
		}

		opClient, err := bank.NewHTTPClient(healthSrv.URL, healthSrv.Client())
		if err != nil {
			t.Fatal(err)
		}
		opClient.SetServiceToken(secretToken)
		res, err := opClient.GetOperationPresence(context.Background(), uuid.New(), uuid.New())
		if err != nil || res.Presence != bank.PresencePresent {
			t.Fatalf("direct authenticated presence check failed: res=%+v err=%v", res, err)
		}
	})
}
