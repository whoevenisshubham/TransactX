package http

import (
	"context"
	"encoding/json"
	"log/slog"
	"net/http"
	"slices"
	"strings"
	"time"

	"github.com/google/uuid"

	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/transactx/backend/internal/accounts"
	"github.com/transactx/backend/internal/analytics"
	"github.com/transactx/backend/internal/audit"
	"github.com/transactx/backend/internal/auth"
	"github.com/transactx/backend/internal/bank"
	"github.com/transactx/backend/internal/chaos"
	"github.com/transactx/backend/internal/circuit"
	"github.com/transactx/backend/internal/common"
	"github.com/transactx/backend/internal/health"
	"github.com/transactx/backend/internal/investigator"
	"github.com/transactx/backend/internal/operations"
	"github.com/transactx/backend/internal/payments"
	"github.com/transactx/backend/internal/recipients"
	"github.com/transactx/backend/internal/reconciliation"
	"github.com/transactx/backend/internal/telemetry"
	"github.com/transactx/backend/internal/users"
)

type Handler struct {
	db                      *pgxpool.Pool
	logger                  *slog.Logger
	auth                    *auth.Service
	users                   *users.Repository
	accountsRepo            *accounts.Repository
	recipients              *recipients.Repository
	payments                *payments.Service
	healthService           *health.Service
	healthTargets           map[string]health.HealthChecker
	circuitBreaker          *circuit.CircuitBreaker
	chaosController         *chaos.Controller
	reconEngine             *reconciliation.Engine
	integrityEngine         *reconciliation.RuntimeIntegrityEngine
	integrityRuns           reconciliation.IntegrityRunStore
	integrityCoordinator    *reconciliation.IntegrityTriggerCoordinator
	activity                activityStore
	eventCursor             operationalCursorStore
	streamPollInterval      time.Duration
	streamHeartbeatInterval time.Duration
	simulationMode          bool
	corsAllowedOrigins      []string
	allowRegistration       bool
	publicDemoAuth          bool
	oidcSlots               chan struct{}
	chaosEnabled            bool
	recoveryControlEnabled  bool
	auditStore              audit.Store
	operationsRepo          *operations.Repository
	operationsSvc           *operations.Service
	traceStore              *telemetry.TraceStore
	telemetryMetrics        *telemetry.Metrics
	analyticsRepo           analytics.Repository
	investigatorSvc         *investigator.Service
}

type RuntimeOptions struct {
	InvestigatorService    *investigator.Service
	SimulationMode         bool
	CORSAllowedOrigins     []string
	ParticipantSources     map[string]reconciliation.LedgerSnapshotSource
	AllowRegistration      bool
	PublicDemoAuth         bool
	ChaosEnabled           bool
	RecoveryControlEnabled bool
	AuditStore             audit.Store
}

func normalizeRuntimeOptions(options []RuntimeOptions) RuntimeOptions {
	result := RuntimeOptions{
		CORSAllowedOrigins:     []string{"http://localhost:5173"},
		AllowRegistration:      true,
		ChaosEnabled:           true,
		RecoveryControlEnabled: true,
	}
	if len(options) > 0 {
		result = options[0]
		if len(result.CORSAllowedOrigins) == 0 {
			result.CORSAllowedOrigins = []string{"http://localhost:5173"}
		}
	}
	return result
}

func NewHandler(db *pgxpool.Pool, logger *slog.Logger, authService *auth.Service, jwtManager *auth.JWTManager) http.Handler {
	return newHandler(db, logger, authService, jwtManager, nil)
}

func NewHandlerWithBankAdapter(db *pgxpool.Pool, logger *slog.Logger, authService *auth.Service, jwtManager *auth.JWTManager, adapter bank.BankAdapter) http.Handler {
	return newHandler(db, logger, authService, jwtManager, adapter)
}

func NewHandlerWithBankAdapters(db *pgxpool.Pool, logger *slog.Logger, authService *auth.Service, jwtManager *auth.JWTManager, adapters map[uuid.UUID]bank.BankAdapter) http.Handler {
	return newHandlerWithAdapters(db, logger, authService, jwtManager, nil, adapters, nil, nil, nil, nil, payments.SelectionModeAdaptive, "")
}

func NewHandlerWithHealth(db *pgxpool.Pool, logger *slog.Logger, authService *auth.Service, jwtManager *auth.JWTManager, healthService *health.Service) http.Handler {
	return newHandlerWithAdapters(db, logger, authService, jwtManager, nil, nil, nil, nil, nil, healthService, payments.SelectionModeAdaptive, "")
}

func NewHandlerWithBankAdaptersAndHealth(db *pgxpool.Pool, logger *slog.Logger, authService *auth.Service, jwtManager *auth.JWTManager, adapters map[uuid.UUID]bank.BankAdapter, healthService *health.Service) http.Handler {
	return newHandlerWithAdapters(db, logger, authService, jwtManager, nil, adapters, nil, nil, nil, healthService, payments.SelectionModeAdaptive, "")
}

func NewHandlerWithBankAdaptersAndHealthTargets(db *pgxpool.Pool, logger *slog.Logger, authService *auth.Service, jwtManager *auth.JWTManager, adapters map[uuid.UUID]bank.BankAdapter, healthTargets map[string]health.HealthChecker, healthService *health.Service) http.Handler {
	return newHandlerWithAdapters(db, logger, authService, jwtManager, nil, adapters, healthTargets, nil, nil, healthService, payments.SelectionModeAdaptive, "")
}

func NewHandlerWithBankAdaptersHealthRouting(db *pgxpool.Pool, logger *slog.Logger, authService *auth.Service, jwtManager *auth.JWTManager, adapters map[uuid.UUID]bank.BankAdapter, healthTargets map[string]health.HealthChecker, routeTargets map[uuid.UUID]string, healthService *health.Service) http.Handler {
	return newHandlerWithAdapters(db, logger, authService, jwtManager, nil, adapters, healthTargets, routeTargets, nil, healthService, payments.SelectionModeAdaptive, "")
}

func NewHandlerWithBankAdaptersHealthRoutingAndChaos(db *pgxpool.Pool, logger *slog.Logger, authService *auth.Service, jwtManager *auth.JWTManager, adapters map[uuid.UUID]bank.BankAdapter, healthTargets map[string]health.HealthChecker, routeTargets map[uuid.UUID]string, healthService *health.Service, chaosController *chaos.Controller) http.Handler {
	return newHandlerWithAdaptersAndChaos(db, logger, authService, jwtManager, nil, adapters, healthTargets, routeTargets, nil, healthService, payments.SelectionModeAdaptive, "", nil, chaosController)
}

func NewHandlerWithBankAdaptersHealthRoutingChaosAndReconciliation(db *pgxpool.Pool, logger *slog.Logger, authService *auth.Service, jwtManager *auth.JWTManager, adapters map[uuid.UUID]bank.BankAdapter, healthTargets map[string]health.HealthChecker, routeTargets map[uuid.UUID]string, healthService *health.Service, chaosController *chaos.Controller, engine *reconciliation.Engine) http.Handler {
	return newHandlerWithRecon(db, logger, authService, jwtManager, nil, adapters, healthTargets, routeTargets, nil, healthService, nil, payments.SelectionModeAdaptive, "", nil, chaosController, engine)
}

func NewHandlerWithBankAdaptersHealthRoutingChaosReconciliationAndRuntimeOptions(db *pgxpool.Pool, logger *slog.Logger, authService *auth.Service, jwtManager *auth.JWTManager, adapters map[uuid.UUID]bank.BankAdapter, healthTargets map[string]health.HealthChecker, routeTargets map[uuid.UUID]string, healthService *health.Service, chaosController *chaos.Controller, engine *reconciliation.Engine, options RuntimeOptions) http.Handler {
	return newHandlerWithRecon(db, logger, authService, jwtManager, nil, adapters, healthTargets, routeTargets, nil, healthService, nil, payments.SelectionModeAdaptive, "", nil, chaosController, engine, options)
}

func NewHandlerWithExecutionTargets(db *pgxpool.Pool, logger *slog.Logger, authService *auth.Service, jwtManager *auth.JWTManager, adapters map[uuid.UUID]bank.BankAdapter, healthTargets map[string]health.HealthChecker, executionTargets map[payments.RouteKey][]payments.ExecutionTarget, healthService *health.Service, mode payments.SelectionMode, staticBaseline string) http.Handler {
	return newHandlerWithAdapters(db, logger, authService, jwtManager, nil, adapters, healthTargets, nil, executionTargets, healthService, mode, staticBaseline)
}

func NewHandlerWithExecutionTargetsAndCircuit(db *pgxpool.Pool, logger *slog.Logger, authService *auth.Service, jwtManager *auth.JWTManager, adapters map[uuid.UUID]bank.BankAdapter, healthTargets map[string]health.HealthChecker, executionTargets map[payments.RouteKey][]payments.ExecutionTarget, healthService *health.Service, mode payments.SelectionMode, staticBaseline string, circuitBreaker *circuit.CircuitBreaker) http.Handler {
	return newHandlerWithAdaptersAndChaos(db, logger, authService, jwtManager, nil, adapters, healthTargets, nil, executionTargets, healthService, mode, staticBaseline, circuitBreaker, nil)
}

func NewHandlerWithChaos(db *pgxpool.Pool, logger *slog.Logger, authService *auth.Service, jwtManager *auth.JWTManager, chaosController *chaos.Controller) http.Handler {
	return newHandlerWithAdaptersAndChaos(db, logger, authService, jwtManager, nil, nil, nil, nil, nil, nil, payments.SelectionModeAdaptive, "", nil, chaosController)
}

func NewHandlerWithReconciliation(db *pgxpool.Pool, logger *slog.Logger, authService *auth.Service, jwtManager *auth.JWTManager, chaosController *chaos.Controller, engine *reconciliation.Engine) http.Handler {
	return newHandlerWithRecon(db, logger, authService, jwtManager, nil, nil, nil, nil, nil, nil, nil, payments.SelectionModeAdaptive, "", nil, chaosController, engine)
}

func NewHandlerWithReconciliationAndRuntimeOptions(db *pgxpool.Pool, logger *slog.Logger, authService *auth.Service, jwtManager *auth.JWTManager, chaosController *chaos.Controller, engine *reconciliation.Engine, options RuntimeOptions) http.Handler {
	return newHandlerWithRecon(db, logger, authService, jwtManager, nil, nil, nil, nil, nil, nil, nil, payments.SelectionModeAdaptive, "", nil, chaosController, engine, options)
}

func NewHandlerWithExecutionTargetsCircuitAndChaos(db *pgxpool.Pool, logger *slog.Logger, authService *auth.Service, jwtManager *auth.JWTManager, adapters map[uuid.UUID]bank.BankAdapter, healthTargets map[string]health.HealthChecker, executionTargets map[payments.RouteKey][]payments.ExecutionTarget, healthService *health.Service, mode payments.SelectionMode, staticBaseline string, circuitBreaker *circuit.CircuitBreaker, chaosController *chaos.Controller) http.Handler {
	return newHandlerWithAdaptersAndChaos(db, logger, authService, jwtManager, nil, adapters, healthTargets, nil, executionTargets, healthService, mode, staticBaseline, circuitBreaker, chaosController)
}

func NewHandlerWithExecutionTargetsCircuitChaosAndReconciliation(db *pgxpool.Pool, logger *slog.Logger, authService *auth.Service, jwtManager *auth.JWTManager, adapters map[uuid.UUID]bank.BankAdapter, healthTargets map[string]health.HealthChecker, executionTargets map[payments.RouteKey][]payments.ExecutionTarget, healthService *health.Service, mode payments.SelectionMode, staticBaseline string, circuitBreaker *circuit.CircuitBreaker, chaosController *chaos.Controller, engine *reconciliation.Engine) http.Handler {
	return newHandlerWithRecon(db, logger, authService, jwtManager, nil, adapters, healthTargets, nil, executionTargets, healthService, nil, mode, staticBaseline, circuitBreaker, chaosController, engine)
}

func NewHandlerWithExecutionTargetsCircuitChaosReconciliationAndRuntimeOptions(db *pgxpool.Pool, logger *slog.Logger, authService *auth.Service, jwtManager *auth.JWTManager, adapters map[uuid.UUID]bank.BankAdapter, healthTargets map[string]health.HealthChecker, executionTargets map[payments.RouteKey][]payments.ExecutionTarget, healthService *health.Service, mode payments.SelectionMode, staticBaseline string, circuitBreaker *circuit.CircuitBreaker, chaosController *chaos.Controller, engine *reconciliation.Engine, options RuntimeOptions) http.Handler {
	return newHandlerWithRecon(db, logger, authService, jwtManager, nil, adapters, healthTargets, nil, executionTargets, healthService, nil, mode, staticBaseline, circuitBreaker, chaosController, engine, options)
}

func newHandler(db *pgxpool.Pool, logger *slog.Logger, authService *auth.Service, jwtManager *auth.JWTManager, adapter bank.BankAdapter) http.Handler {
	return newHandlerWithAdaptersAndChaos(db, logger, authService, jwtManager, adapter, nil, nil, nil, nil, nil, payments.SelectionModeAdaptive, "", nil, nil)
}

func newHandlerWithAdapters(db *pgxpool.Pool, logger *slog.Logger, authService *auth.Service, jwtManager *auth.JWTManager, adapter bank.BankAdapter, adapters map[uuid.UUID]bank.BankAdapter, healthTargets map[string]health.HealthChecker, routeTargets map[uuid.UUID]string, executionTargets map[payments.RouteKey][]payments.ExecutionTarget, healthService *health.Service, mode payments.SelectionMode, staticBaseline string, circuitBreakers ...*circuit.CircuitBreaker) http.Handler {
	var cb *circuit.CircuitBreaker
	if len(circuitBreakers) > 0 {
		cb = circuitBreakers[0]
	}
	return newHandlerWithAdaptersAndChaos(db, logger, authService, jwtManager, adapter, adapters, healthTargets, routeTargets, executionTargets, healthService, mode, staticBaseline, cb, nil)
}

func newHandlerWithAdaptersAndChaos(db *pgxpool.Pool, logger *slog.Logger, authService *auth.Service, jwtManager *auth.JWTManager, adapter bank.BankAdapter, adapters map[uuid.UUID]bank.BankAdapter, healthTargets map[string]health.HealthChecker, routeTargets map[uuid.UUID]string, executionTargets map[payments.RouteKey][]payments.ExecutionTarget, healthService *health.Service, mode payments.SelectionMode, staticBaseline string, circuitBreaker *circuit.CircuitBreaker, chaosController *chaos.Controller) http.Handler {
	return newHandlerWithRecon(db, logger, authService, jwtManager, adapter, adapters, healthTargets, routeTargets, executionTargets, healthService, nil, mode, staticBaseline, circuitBreaker, chaosController, nil)
}

func newHandlerWithRecon(db *pgxpool.Pool, logger *slog.Logger, authService *auth.Service, jwtManager *auth.JWTManager, adapter bank.BankAdapter, adapters map[uuid.UUID]bank.BankAdapter, healthTargets map[string]health.HealthChecker, routeTargets map[uuid.UUID]string, executionTargets map[payments.RouteKey][]payments.ExecutionTarget, healthService *health.Service, _ *circuit.CircuitBreaker, mode payments.SelectionMode, staticBaseline string, circuitBreaker *circuit.CircuitBreaker, chaosController *chaos.Controller, reconEngine *reconciliation.Engine, runtimeOptions ...RuntimeOptions) http.Handler {
	options := normalizeRuntimeOptions(runtimeOptions)
	if logger == nil {
		logger = slog.Default()
	}
	handler := &Handler{
		db:                     db,
		logger:                 logger,
		auth:                   authService,
		users:                  users.NewRepository(db),
		accountsRepo:           accounts.NewRepository(db),
		recipients:             recipients.NewRepository(db),
		healthService:          healthService,
		healthTargets:          healthTargets,
		circuitBreaker:         circuitBreaker,
		chaosController:        chaosController,
		reconEngine:            reconEngine,
		simulationMode:         options.SimulationMode,
		corsAllowedOrigins:     append([]string(nil), options.CORSAllowedOrigins...),
		allowRegistration:      options.AllowRegistration,
		publicDemoAuth:         options.PublicDemoAuth && options.SimulationMode && !options.AllowRegistration,
		oidcSlots:              make(chan struct{}, 1),
		chaosEnabled:           options.ChaosEnabled,
		recoveryControlEnabled: options.RecoveryControlEnabled,
		auditStore:             options.AuditStore,
		investigatorSvc:        options.InvestigatorService,
	}
	if db != nil {
		handler.integrityRuns = reconciliation.NewPostgresIntegrityRunStore(db)
		financialStore := reconciliation.NewProductionPostgresFinancialDataStore(db).WithAuthoritativeSources(options.ParticipantSources)
		handler.integrityEngine = reconciliation.NewRuntimeIntegrityEngine(financialStore, handler.integrityRuns)
		handler.integrityCoordinator = reconciliation.NewIntegrityTriggerCoordinator(handler.integrityEngine, 2*time.Second)
		if logger != nil {
			handler.integrityCoordinator.SetErrorObserver(func(err error) { logger.Error("automatic integrity scan failed", "error", err) })
		}
		handler.activity = newPostgresActivityStore(db)
		handler.eventCursor = newPostgresOperationalCursorStore(db)
		handler.operationsRepo = operations.NewRepository(db)
		handler.operationsSvc = operations.NewService(handler.operationsRepo, adapters, logger)
		handler.traceStore = telemetry.NewTraceStore(db, logger)
		handler.telemetryMetrics = telemetry.NewMetrics()
		handler.analyticsRepo = analytics.NewPostgresRepository(db)
		if handler.investigatorSvc == nil {
			corpusRepo, _ := investigator.NewPostgresCorpusRepository(db)
			investigatorStore, _ := investigator.NewPostgresInvestigationStore(db, time.Now)
			bridgedEvidence := investigator.BridgedEvidenceReader{
				Source: &httpOpsEvidenceSource{ops: handler.operationsSvc},
			}
			deps := investigator.ToolDependencies{
				Evidence:  bridgedEvidence,
				Runbooks:  corpusRepo,
				Recovery:  &httpOpsRecoveryReader{ops: handler.operationsSvc},
				Trace:     &httpOpsTraceReader{traceStore: handler.traceStore},
				Analytics: &httpOpsAnalyticsReader{repo: handler.analyticsRepo},
			}
			handler.investigatorSvc, _ = investigator.NewService(investigator.DefaultServiceConfig(), investigatorStore, deps)
		}
	}
	if adapters != nil {
		if executionTargets != nil {
			handler.payments = payments.NewServiceWithExecutionTargets(handler.accountsRepo, handler.recipients, payments.NewRepository(db), adapters, executionTargets, healthService, mode, staticBaseline)
		} else if routeTargets != nil {
			handler.payments = payments.NewServiceWithAdaptiveRouting(handler.accountsRepo, handler.recipients, payments.NewRepository(db), adapters, routeTargets, healthService)
		} else {
			handler.payments = payments.NewServiceWithAdapters(handler.accountsRepo, handler.recipients, payments.NewRepository(db), adapters)
		}
	} else {
		handler.payments = payments.NewService(handler.accountsRepo, handler.recipients, payments.NewRepository(db), adapter)
	}
	if handler.circuitBreaker != nil && handler.payments != nil {
		handler.payments.SetCircuitEligibility(handler.circuitBreaker.EligibilityHook())
	}
	if handler.circuitBreaker != nil && handler.healthService != nil {
		handler.healthService.SetSampleObserver(handler.circuitBreaker.RecordHealthSample)
		handler.healthService.SetProbeGate(handler.circuitBreaker)
	}
	opsReadRole := auth.RequireRole(users.RoleOpsAdmin, users.RoleOpsViewer)
	opsWriteRole := auth.RequireRole(users.RoleOpsAdmin)

	mux := http.NewServeMux()
	mux.HandleFunc("GET /health", handler.health)
	mux.HandleFunc("GET /health/db", handler.databaseHealth)
	mux.HandleFunc("GET /healthz", handler.healthz)
	mux.HandleFunc("GET /readyz", handler.readyz)
	if healthService != nil {
		mux.Handle("GET /api/ops/health/{targetID}", auth.Authentication(jwtManager, opsReadRole(http.HandlerFunc(handler.healthSnapshot))))
		mux.Handle("POST /api/ops/health/{targetID}/sample", auth.Authentication(jwtManager, opsWriteRole(http.HandlerFunc(handler.healthSample))))
	}
	if handler.circuitBreaker != nil {
		mux.Handle("GET /api/ops/circuit", auth.Authentication(jwtManager, opsReadRole(http.HandlerFunc(handler.circuitSnapshots))))
		mux.Handle("GET /api/ops/circuit/{targetID}", auth.Authentication(jwtManager, opsReadRole(http.HandlerFunc(handler.circuitSnapshot))))
		mux.Handle("GET /api/ops/circuit/{targetID}/events", auth.Authentication(jwtManager, opsReadRole(http.HandlerFunc(handler.circuitEvents))))
	}
	if handler.chaosController != nil {
		mux.Handle("POST /api/ops/chaos/start", auth.Authentication(jwtManager, opsWriteRole(http.HandlerFunc(handler.chaosStart))))
		mux.Handle("GET /api/ops/chaos/scenarios", auth.Authentication(jwtManager, opsReadRole(http.HandlerFunc(handler.chaosScenarios))))
		mux.Handle("GET /api/ops/chaos/scenarios/{scenarioID}", auth.Authentication(jwtManager, opsReadRole(http.HandlerFunc(handler.chaosScenario))))
		mux.Handle("POST /api/ops/chaos/scenarios/{scenarioID}/stop", auth.Authentication(jwtManager, opsWriteRole(http.HandlerFunc(handler.chaosStop))))
		mux.Handle("POST /api/ops/chaos/reset", auth.Authentication(jwtManager, opsWriteRole(http.HandlerFunc(handler.chaosReset))))
	}
	if handler.simulationMode {
		mux.Handle("POST /api/ops/chaos/ledger-corruption-fixture", auth.Authentication(jwtManager, opsWriteRole(http.HandlerFunc(handler.ledgerCorruptionFixture))))
	}
	mux.Handle("POST /api/ops/integrity/check", auth.Authentication(jwtManager, opsWriteRole(http.HandlerFunc(handler.integrityCheck))))
	mux.Handle("GET /api/ops/integrity/status", auth.Authentication(jwtManager, opsReadRole(http.HandlerFunc(handler.integrityStatus))))
	mux.Handle("GET /api/ops/integrity/runs/{runID}", auth.Authentication(jwtManager, opsReadRole(http.HandlerFunc(handler.integrityRun))))
	mux.Handle("GET /api/ops/routing/distribution", auth.Authentication(jwtManager, opsReadRole(http.HandlerFunc(handler.routingDistribution))))
	mux.Handle("GET /api/ops/activity", auth.Authentication(jwtManager, opsReadRole(http.HandlerFunc(handler.activityFeed))))
	mux.Handle("GET /api/ops/runtime", auth.Authentication(jwtManager, opsReadRole(http.HandlerFunc(handler.runtimeStatus))))
	mux.Handle("GET /api/ops/events/stream", auth.Authentication(jwtManager, opsReadRole(http.HandlerFunc(handler.operationalEvents))))
	mux.Handle("GET /api/ops/traces/{traceID}", auth.Authentication(jwtManager, opsReadRole(http.HandlerFunc(handler.opsTraceDetails))))
	// Reconciliation endpoints are always registered; the handler returns
	// NOT_FOUND gracefully when no engine is configured.
	mux.Handle("POST /api/ops/reconciliation/runs", auth.Authentication(jwtManager, opsWriteRole(http.HandlerFunc(handler.reconciliationCreateRun))))
	mux.Handle("GET /api/ops/reconciliation/runs", auth.Authentication(jwtManager, opsReadRole(http.HandlerFunc(handler.reconciliationListRuns))))
	mux.Handle("GET /api/ops/reconciliation/runs/{runID}", auth.Authentication(jwtManager, opsReadRole(http.HandlerFunc(handler.reconciliationGetRun))))
	mux.Handle("GET /api/ops/reconciliation/runs/{runID}/discrepancies", auth.Authentication(jwtManager, opsReadRole(http.HandlerFunc(handler.reconciliationListDiscrepancies))))
	mux.Handle("GET /api/ops/reconciliation/tree/root", auth.Authentication(jwtManager, opsReadRole(http.HandlerFunc(handler.reconciliationTreeRoot))))
	mux.Handle("GET /api/ops/reconciliation/tree/children", auth.Authentication(jwtManager, opsReadRole(http.HandlerFunc(handler.reconciliationTreeChildren))))
	mux.Handle("GET /api/ops/reconciliation/proof/{operationID}", auth.Authentication(jwtManager, opsReadRole(http.HandlerFunc(handler.reconciliationGetProof))))
	mux.Handle("POST /api/ops/reconciliation/proof/verify", auth.Authentication(jwtManager, opsWriteRole(http.HandlerFunc(handler.reconciliationVerifyProof))))
	if handler.operationsSvc != nil {
		mux.Handle("GET /api/ops/worklist", auth.Authentication(jwtManager, opsReadRole(http.HandlerFunc(handler.opsWorklist))))
		mux.Handle("GET /api/ops/payments/{paymentID}/evidence", auth.Authentication(jwtManager, opsReadRole(http.HandlerFunc(handler.opsPaymentEvidence))))
		mux.Handle("GET /api/ops/payments/{paymentID}/recovery-attempts", auth.Authentication(jwtManager, opsReadRole(http.HandlerFunc(handler.opsPaymentRecoveryAttempts))))
		mux.Handle("POST /api/ops/payments/{paymentID}/recovery/recheck", auth.Authentication(jwtManager, opsWriteRole(http.HandlerFunc(handler.opsPaymentRecoveryRecheck))))
		mux.Handle("GET /api/ops/payments/{paymentID}/evidence/export", auth.Authentication(jwtManager, opsReadRole(http.HandlerFunc(handler.opsPaymentEvidenceExport))))
	}
	mux.Handle("GET /api/ops/analytics/windows", auth.Authentication(jwtManager, opsReadRole(http.HandlerFunc(handler.opsAnalyticsWindows))))
	mux.Handle("GET /api/ops/metrics/summary", auth.Authentication(jwtManager, opsReadRole(http.HandlerFunc(handler.opsMetricsSummary))))
	mux.Handle("POST /api/ops/investigations", auth.Authentication(jwtManager, opsReadRole(http.HandlerFunc(handler.opsCreateInvestigation))))
	mux.Handle("GET /api/ops/investigations/{investigationID}", auth.Authentication(jwtManager, opsReadRole(http.HandlerFunc(handler.opsGetInvestigation))))
	mux.HandleFunc("POST /api/auth/register", handler.register)
	mux.HandleFunc("POST /api/auth/login", handler.login)
	mux.HandleFunc("POST /api/auth/demo", handler.demoLogin)
	mux.HandleFunc("GET /api/auth/options", handler.authOptions)
	mux.HandleFunc("GET /api/auth/oidc/google/start", handler.googleStart)
	mux.HandleFunc("GET /api/auth/oidc/google/callback", handler.googleCallback)
	mux.HandleFunc("POST /api/auth/oidc/exchange", handler.googleExchange)
	mux.Handle("GET /api/me", auth.Authentication(jwtManager, http.HandlerFunc(handler.me)))
	mux.Handle("GET /api/accounts", auth.Authentication(jwtManager, auth.RequireRole(auth.PublicRoles()...)(http.HandlerFunc(handler.accounts))))
	mux.Handle("GET /api/accounts/{accountID}", auth.Authentication(jwtManager, auth.RequireRole(auth.PublicRoles()...)(http.HandlerFunc(handler.account))))
	mux.Handle("GET /api/recipients/{paymentIdentifier}", auth.Authentication(jwtManager, auth.RequireRole(auth.PublicRoles()...)(http.HandlerFunc(handler.recipient))))
	mux.Handle("POST /api/payments", auth.Authentication(jwtManager, auth.RequireRole(auth.PublicRoles()...)(http.HandlerFunc(handler.createPayment))))
	mux.Handle("GET /api/payments", auth.Authentication(jwtManager, auth.RequireRole(auth.PublicRoles()...)(http.HandlerFunc(handler.paymentsList))))
	mux.Handle("GET /api/payments/{paymentID}", auth.Authentication(jwtManager, auth.RequireRole(auth.PublicRoles()...)(http.HandlerFunc(handler.paymentDetails))))
	mux.Handle("GET /api/payments/idempotency/{key}", auth.Authentication(jwtManager, auth.RequireRole(auth.PublicRoles()...)(http.HandlerFunc(handler.paymentByIdempotencyKey))))
	mux.Handle("GET /api/merchant/receive-info", auth.Authentication(jwtManager, auth.RequireRole(users.RoleMerchant)(http.HandlerFunc(handler.merchantReceiveInfo))))
	return common.RequestIDMiddleware(cors(mux, handler.corsAllowedOrigins))
}

func (h *Handler) runtimeStatus(writer http.ResponseWriter, request *http.Request) {
	mode, modelStatus := "unavailable", "unavailable"
	if h.investigatorSvc != nil {
		mode, modelStatus = h.investigatorSvc.RuntimeStatus()
	}
	writeData(writer, http.StatusOK, request, map[string]any{
		"simulationMode":         h.simulationMode,
		"allowRegistration":      h.allowRegistration,
		"chaosEnabled":           h.chaosEnabled,
		"recoveryControlEnabled": h.recoveryControlEnabled,
		"canControlRecovery":     h.recoveryControlEnabled,
		"canRunChaos":            h.chaosEnabled,
		"canInvestigate":         h.investigatorSvc != nil,
		"investigatorMode":       mode,
		"traceCollectionEnabled": h.traceStore != nil,
		"analyticsEnabled":       h.analyticsRepo != nil,
		"modelStatus":            modelStatus,
	})
}

// SetAnalyticsRepository allows test injection of an analytics repository.
func (h *Handler) SetAnalyticsRepository(repo analytics.Repository) {
	h.analyticsRepo = repo
}

// SetInvestigatorService allows test injection of an investigator service.
func (h *Handler) SetInvestigatorService(svc *investigator.Service) {
	h.investigatorSvc = svc
}

func (h *Handler) health(writer http.ResponseWriter, request *http.Request) {
	writeData(writer, http.StatusOK, request, map[string]string{"status": "ok", "service": "transactx-api"})
}

func (h *Handler) databaseHealth(writer http.ResponseWriter, request *http.Request) {
	if h.db == nil {
		writeAPIError(writer, request, common.NewAPIError("SERVICE_UNAVAILABLE", "database unconfigured", http.StatusServiceUnavailable))
		return
	}
	if err := h.db.Ping(request.Context()); err != nil {
		h.logger.Warn("database readiness check failed", "request_id", common.GetRequestID(request), "error", err)
		writeAPIError(writer, request, common.NewAPIError("INTERNAL_ERROR", "database unavailable", http.StatusServiceUnavailable))
		return
	}
	writeData(writer, http.StatusOK, request, map[string]string{"status": "ok"})
}

// healthz provides process liveness without checking downstream dependencies.
func (h *Handler) healthz(writer http.ResponseWriter, request *http.Request) {
	writeData(writer, http.StatusOK, request, map[string]any{"status": "ok", "service": "transactx-api", "liveness": true})
}

// readyz provides dependency readiness, checking database ping with a 2-second timeout.
func (h *Handler) readyz(writer http.ResponseWriter, request *http.Request) {
	if h.db == nil {
		writeAPIError(writer, request, common.NewAPIError("SERVICE_UNAVAILABLE", "database unconfigured", http.StatusServiceUnavailable))
		return
	}
	ctx, cancel := context.WithTimeout(request.Context(), 2*time.Second)
	defer cancel()
	if err := h.db.Ping(ctx); err != nil {
		h.logger.Warn("readiness check failed", "request_id", common.GetRequestID(request), "error", err)
		writeAPIError(writer, request, common.NewAPIError("SERVICE_UNAVAILABLE", "database unavailable", http.StatusServiceUnavailable))
		return
	}
	writeData(writer, http.StatusOK, request, map[string]any{"status": "ok", "service": "transactx-api", "readiness": true})
}

func writeData(writer http.ResponseWriter, status int, request *http.Request, data any) {
	writer.Header().Set("Content-Type", "application/json")
	writer.WriteHeader(status)
	_ = json.NewEncoder(writer).Encode(map[string]any{"requestId": common.GetRequestID(request), "data": data})
}

func writeAPIError(writer http.ResponseWriter, request *http.Request, err *common.APIError) {
	common.WriteError(writer, common.GetRequestID(request), err)
}

func cors(next http.Handler, allowedOrigins []string) http.Handler {
	return http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		origin := strings.TrimSpace(request.Header.Get("Origin"))
		if origin != "" && slices.Contains(allowedOrigins, origin) {
			writer.Header().Set("Access-Control-Allow-Origin", origin)
			writer.Header().Set("Vary", "Origin")
		}
		writer.Header().Set("Access-Control-Allow-Methods", "GET, POST, OPTIONS")
		writer.Header().Set("Access-Control-Allow-Headers", "Content-Type, Authorization, Idempotency-Key, X-Request-ID")
		if request.Method == http.MethodOptions {
			writer.WriteHeader(http.StatusNoContent)
			return
		}
		next.ServeHTTP(writer, request)
	})
}
