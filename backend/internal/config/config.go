package config

import (
	"encoding/json"
	"errors"
	"fmt"
	"github.com/transactx/backend/internal/auth"
	"net/netip"
	"net/url"
	"os"
	"slices"
	"strconv"
	"strings"
	"time"
)

// ExecutionTargetConfig defines an explicit execution target and its associated health and execution endpoints.
// Fields:
//
//	candidateID: unique candidate route identity (e.g. "direct", "rail-b")
//	executionTargetID: switch-level execution route/rail identity (e.g. "RAIL-A", "RAIL-B")
//	sourceBank: logical source bank code (e.g. "BANK-A")
//	destinationBank: logical destination bank code (e.g. "BANK-B")
//	endpoint: required health probe endpoint associated with ExecutionTargetID
//	sourceEndpoint: optional source execution endpoint (falls back to source bank default adapter)
//	destinationEndpoint: optional destination execution endpoint (falls back to destination bank default adapter)
type ExecutionTargetConfig struct {
	CandidateID         string `json:"candidateId"`
	ExecutionTargetID   string `json:"executionTargetId"`
	SourceBank          string `json:"sourceBank"`
	DestinationBank     string `json:"destinationBank"`
	Endpoint            string `json:"endpoint"`
	SourceEndpoint      string `json:"sourceEndpoint,omitempty"`
	DestinationEndpoint string `json:"destinationEndpoint,omitempty"`
}

func (c *ExecutionTargetConfig) UnmarshalJSON(data []byte) error {
	type alias struct {
		CandidateIDCamel string `json:"candidateId"`
		CandidateIDSnake string `json:"candidate_id"`
		TargetIDCamel    string `json:"executionTargetId"`
		TargetIDSnake    string `json:"execution_target_id"`
		SrcBankCamel     string `json:"sourceBank"`
		SrcBankSnake     string `json:"source_bank"`
		DstBankCamel     string `json:"destinationBank"`
		DstBankSnake     string `json:"destination_bank"`
		Endpoint         string `json:"endpoint"`
		SrcEndpointCamel string `json:"sourceEndpoint"`
		SrcEndpointSnake string `json:"source_endpoint"`
		DstEndpointCamel string `json:"destinationEndpoint"`
		DstEndpointSnake string `json:"destination_endpoint"`
	}
	var a alias
	if err := json.Unmarshal(data, &a); err != nil {
		return err
	}
	c.CandidateID = firstNonEmpty(a.CandidateIDCamel, a.CandidateIDSnake)
	c.ExecutionTargetID = firstNonEmpty(a.TargetIDCamel, a.TargetIDSnake)
	c.SourceBank = firstNonEmpty(a.SrcBankCamel, a.SrcBankSnake)
	c.DestinationBank = firstNonEmpty(a.DstBankCamel, a.DstBankSnake)
	c.Endpoint = a.Endpoint
	c.SourceEndpoint = firstNonEmpty(a.SrcEndpointCamel, a.SrcEndpointSnake)
	c.DestinationEndpoint = firstNonEmpty(a.DstEndpointCamel, a.DstEndpointSnake)
	return nil
}

type Config struct {
	Address                   string
	DatabaseURL               string
	JWTSecret                 string
	JWTIssuer                 string
	JWTLifetime               time.Duration
	DefaultBankCode           string
	DevelopmentMode           bool
	BankAURL                  string
	BankACode                 string
	BankBURL                  string
	BankBCode                 string
	SimulationMode            bool
	ParticipantProvisioning   bool
	CORSAllowedOrigins        []string
	RoutingMode               string
	RoutingStaticBaseline     string
	ExecutionTargets          []ExecutionTargetConfig
	CircuitFailureThreshold   int
	CircuitTimeoutThreshold   int
	CircuitRollingWindow      time.Duration
	CircuitOpenCooldown       time.Duration
	CircuitHalfOpenProbeLimit int
	CircuitSuccessThreshold   int
	CircuitRestorationSteps   int
	CircuitSuccessPolicy      string
	DBMaxConns                int
	PaymentConcurrency        int
	MigrationsDir             string
	RecoveryEnabled           bool
	RecoveryConcurrency       int
	RecoveryStaleAfter        time.Duration
	RecoveryScanInterval      time.Duration
	RecoveryLease             time.Duration
	RecoveryHeartbeat         time.Duration
	RecoveryAttemptTimeout    time.Duration
	RecoveryMaxAttempts       int
	WorkerJobFamilies         []string
	WorkerLabel               string
	BuildSHA                  string
	AllowRegistration         bool
	PublicDemoAuth            bool
	GoogleOAuthEnabled        bool
	GoogleOAuth               auth.GoogleConfig
	GeminiEnabled             bool
	GeminiAPIKey              string
	GeminiModel               string
	GeminiProvider            string
	GeminiProjectID           string
	GeminiOwnerReview         string
	ChaosEnabled              bool
	RecoveryControlEnabled    bool
	BankAServiceToken         string
	BankBServiceToken         string
}

func Load() (Config, error) {
	developmentMode, err := strconv.ParseBool(getEnv("APP_DEVELOPMENT", "false"))
	if err != nil {
		return Config{}, fmt.Errorf("APP_DEVELOPMENT must be true or false: %w", err)
	}
	simulationMode, err := strconv.ParseBool(getEnv("TX_SIMULATION_MODE", "false"))
	if err != nil {
		return Config{}, fmt.Errorf("TX_SIMULATION_MODE must be true or false: %w", err)
	}
	participantProvisioning, err := strconv.ParseBool(getEnv("TX_PARTICIPANT_PROVISIONING", "false"))
	if err != nil {
		return Config{}, fmt.Errorf("TX_PARTICIPANT_PROVISIONING must be true or false: %w", err)
	}
	if participantProvisioning && !simulationMode {
		return Config{}, errors.New("TX_PARTICIPANT_PROVISIONING requires TX_SIMULATION_MODE=true")
	}
	corsAllowedOrigins, err := parseAllowedOrigins(getEnv("CORS_ALLOWED_ORIGINS", "http://localhost:5173"))
	if err != nil {
		return Config{}, err
	}

	jwtLifetime, err := time.ParseDuration(getEnv("JWT_LIFETIME", "15m"))
	if err != nil || jwtLifetime <= 0 {
		return Config{}, errors.New("JWT_LIFETIME must be a positive duration")
	}

	routingMode := strings.ToUpper(strings.TrimSpace(getEnv("ROUTING_MODE", "ADAPTIVE")))
	if routingMode != "STATIC" && routingMode != "ADAPTIVE" {
		return Config{}, fmt.Errorf("ROUTING_MODE must be STATIC or ADAPTIVE: %q", routingMode)
	}

	routingStaticBaseline := strings.TrimSpace(os.Getenv("ROUTING_STATIC_BASELINE"))

	executionTargets, err := ParseExecutionTargetConfig(os.Getenv("ROUTING_TARGETS"))
	if err != nil {
		return Config{}, fmt.Errorf("ROUTING_TARGETS invalid: %w", err)
	}

	circuitFailureThreshold, err := strconv.Atoi(getEnv("CIRCUIT_FAILURE_THRESHOLD", "5"))
	if err != nil || circuitFailureThreshold <= 0 {
		return Config{}, fmt.Errorf("CIRCUIT_FAILURE_THRESHOLD must be a positive integer: %w", err)
	}

	circuitTimeoutThreshold, err := strconv.Atoi(getEnv("CIRCUIT_TIMEOUT_THRESHOLD", "0"))
	if err != nil || circuitTimeoutThreshold < 0 {
		return Config{}, fmt.Errorf("CIRCUIT_TIMEOUT_THRESHOLD must be a non-negative integer: %w", err)
	}

	circuitRollingWindow, err := time.ParseDuration(getEnv("CIRCUIT_ROLLING_WINDOW", "60s"))
	if err != nil || circuitRollingWindow <= 0 {
		return Config{}, fmt.Errorf("CIRCUIT_ROLLING_WINDOW must be a positive duration: %w", err)
	}

	circuitOpenCooldown, err := time.ParseDuration(getEnv("CIRCUIT_OPEN_COOLDOWN", "30s"))
	if err != nil || circuitOpenCooldown <= 0 {
		return Config{}, fmt.Errorf("CIRCUIT_OPEN_COOLDOWN must be a positive duration: %w", err)
	}

	circuitHalfOpenProbeLimit, err := strconv.Atoi(getEnv("CIRCUIT_HALF_OPEN_PROBE_LIMIT", "2"))
	if err != nil || circuitHalfOpenProbeLimit <= 0 {
		return Config{}, fmt.Errorf("CIRCUIT_HALF_OPEN_PROBE_LIMIT must be a positive integer: %w", err)
	}

	circuitSuccessThreshold, err := strconv.Atoi(getEnv("CIRCUIT_SUCCESS_THRESHOLD", "2"))
	if err != nil || circuitSuccessThreshold <= 0 {
		return Config{}, fmt.Errorf("CIRCUIT_SUCCESS_THRESHOLD must be a positive integer: %w", err)
	}

	circuitRestorationSteps, err := strconv.Atoi(getEnv("CIRCUIT_RESTORATION_STEPS", "3"))
	if err != nil || circuitRestorationSteps < 1 {
		return Config{}, fmt.Errorf("CIRCUIT_RESTORATION_STEPS must be an integer >= 1: %w", err)
	}

	circuitSuccessPolicy := strings.ToUpper(strings.TrimSpace(getEnv("CIRCUIT_SUCCESS_POLICY", "DECREMENT")))
	if circuitSuccessPolicy != "DECREMENT" && circuitSuccessPolicy != "RESET" {
		return Config{}, fmt.Errorf("CIRCUIT_SUCCESS_POLICY must be DECREMENT or RESET: %q", circuitSuccessPolicy)
	}

	dbMaxConns, err := strconv.Atoi(getEnv("TX_DB_MAX_CONNS", "8"))
	if err != nil || dbMaxConns <= 0 {
		return Config{}, fmt.Errorf("TX_DB_MAX_CONNS must be a positive integer: %w", err)
	}

	paymentConcurrency, err := strconv.Atoi(getEnv("TX_PAYMENT_CONCURRENCY", "2"))
	if err != nil || paymentConcurrency <= 0 {
		return Config{}, fmt.Errorf("TX_PAYMENT_CONCURRENCY must be a positive integer: %w", err)
	}

	if dbMaxConns < 3 {
		return Config{}, fmt.Errorf("TX_DB_MAX_CONNS must be at least 3 to allow concurrency plus 2 query reserve: %d", dbMaxConns)
	}
	if paymentConcurrency > dbMaxConns-2 {
		return Config{}, fmt.Errorf("TX_PAYMENT_CONCURRENCY (%d) exceeds pool capacity preserving 2 query reserve (TX_DB_MAX_CONNS=%d)", paymentConcurrency, dbMaxConns)
	}

	recoveryEnabled, err := strconv.ParseBool(getEnv("TX_RECOVERY_ENABLED", "true"))
	if err != nil {
		return Config{}, fmt.Errorf("TX_RECOVERY_ENABLED must be true or false: %w", err)
	}

	recoveryConcurrency, err := strconv.Atoi(getEnv("TX_RECOVERY_CONCURRENCY", "2"))
	if err != nil || recoveryConcurrency <= 0 {
		return Config{}, fmt.Errorf("TX_RECOVERY_CONCURRENCY must be a positive integer: %w", err)
	}
	if recoveryConcurrency > dbMaxConns-2 {
		return Config{}, fmt.Errorf("TX_RECOVERY_CONCURRENCY (%d) exceeds pool capacity preserving 2 query reserve (TX_DB_MAX_CONNS=%d)", recoveryConcurrency, dbMaxConns)
	}

	recoveryStaleAfter, err := time.ParseDuration(getEnv("TX_RECOVERY_STALE_AFTER", "30s"))
	if err != nil || recoveryStaleAfter <= 0 {
		return Config{}, fmt.Errorf("TX_RECOVERY_STALE_AFTER must be a positive duration: %w", err)
	}

	recoveryScanInterval, err := time.ParseDuration(getEnv("TX_RECOVERY_SCAN_INTERVAL", "10s"))
	if err != nil || recoveryScanInterval <= 0 {
		return Config{}, fmt.Errorf("TX_RECOVERY_SCAN_INTERVAL must be a positive duration: %w", err)
	}

	recoveryLease, err := time.ParseDuration(getEnv("TX_RECOVERY_LEASE", "60s"))
	if err != nil || recoveryLease <= 0 {
		return Config{}, fmt.Errorf("TX_RECOVERY_LEASE must be a positive duration: %w", err)
	}

	recoveryHeartbeat, err := time.ParseDuration(getEnv("TX_RECOVERY_HEARTBEAT", "15s"))
	if err != nil || recoveryHeartbeat <= 0 {
		return Config{}, fmt.Errorf("TX_RECOVERY_HEARTBEAT must be a positive duration: %w", err)
	}

	recoveryAttemptTimeout, err := time.ParseDuration(getEnv("TX_RECOVERY_ATTEMPT_TIMEOUT", "20s"))
	if err != nil || recoveryAttemptTimeout <= 0 {
		return Config{}, fmt.Errorf("TX_RECOVERY_ATTEMPT_TIMEOUT must be a positive duration: %w", err)
	}

	recoveryMaxAttempts, err := strconv.Atoi(getEnv("TX_RECOVERY_MAX_ATTEMPTS", "20"))
	if err != nil || recoveryMaxAttempts <= 0 {
		return Config{}, fmt.Errorf("TX_RECOVERY_MAX_ATTEMPTS must be a positive integer: %w", err)
	}

	if recoveryAttemptTimeout >= recoveryLease {
		return Config{}, fmt.Errorf("TX_RECOVERY_ATTEMPT_TIMEOUT (%v) must be strictly less than TX_RECOVERY_LEASE (%v)", recoveryAttemptTimeout, recoveryLease)
	}
	if recoveryHeartbeat >= recoveryLease {
		return Config{}, fmt.Errorf("TX_RECOVERY_HEARTBEAT (%v) must be strictly less than TX_RECOVERY_LEASE (%v)", recoveryHeartbeat, recoveryLease)
	}

	var workerJobFamilies []string
	if rawFamilies := strings.TrimSpace(getEnv("TX_JOB_FAMILIES", "recovery")); rawFamilies != "" {
		for _, part := range strings.Split(rawFamilies, ",") {
			trimmed := strings.TrimSpace(part)
			if trimmed != "" {
				workerJobFamilies = append(workerJobFamilies, trimmed)
			}
		}
	}
	if len(workerJobFamilies) == 0 {
		workerJobFamilies = []string{"recovery"}
	}

	workerLabel := strings.TrimSpace(getEnv("TX_WORKER_LABEL", "transactx-worker"))
	buildSHA := strings.TrimSpace(getEnv("TX_BUILD_SHA", getEnv("GIT_COMMIT", getEnv("BUILD_SHA", "dev"))))

	defaultControlBool := "false"
	if developmentMode {
		defaultControlBool = "true"
	}
	allowRegistration, err := strconv.ParseBool(getEnv("TX_ALLOW_REGISTRATION", defaultControlBool))
	if err != nil {
		return Config{}, fmt.Errorf("TX_ALLOW_REGISTRATION must be true or false: %w", err)
	}
	publicDemoAuth, err := strconv.ParseBool(getEnv("TX_PUBLIC_DEMO_AUTH", "false"))
	if err != nil {
		return Config{}, fmt.Errorf("TX_PUBLIC_DEMO_AUTH must be true or false: %w", err)
	}
	if publicDemoAuth && (!simulationMode || allowRegistration) {
		return Config{}, errors.New("TX_PUBLIC_DEMO_AUTH requires simulation mode and disabled public registration")
	}
	googleEnabled, err := strconv.ParseBool(getEnv("GOOGLE_OAUTH_ENABLED", "false"))
	if err != nil {
		return Config{}, errors.New("GOOGLE_OAUTH_ENABLED must be true or false")
	}
	googleConfig := auth.GoogleConfig{ClientID: os.Getenv("GOOGLE_OAUTH_CLIENT_ID"), ClientSecret: os.Getenv("GOOGLE_OAUTH_CLIENT_SECRET"), RedirectURI: os.Getenv("GOOGLE_OAUTH_REDIRECT_URI"), FrontendOrigin: os.Getenv("OAUTH_FRONTEND_ORIGIN")}
	if googleEnabled {
		if !simulationMode || !participantProvisioning || allowRegistration {
			return Config{}, errors.New("Google demo sign-in requires simulation, participant provisioning and disabled public registration")
		}
		if err := googleConfig.Validate(); err != nil {
			return Config{}, err
		}
	}
	geminiEnabled, err := strconv.ParseBool(getEnv("TX_GEMINI_ENABLED", "false"))
	if err != nil {
		return Config{}, errors.New("TX_GEMINI_ENABLED must be true or false")
	}
	chaosEnabled, err := strconv.ParseBool(getEnv("TX_CHAOS_ENABLED", defaultControlBool))
	if err != nil {
		return Config{}, fmt.Errorf("TX_CHAOS_ENABLED must be true or false: %w", err)
	}
	recoveryControlEnabled, err := strconv.ParseBool(getEnv("TX_RECOVERY_CONTROL_ENABLED", defaultControlBool))
	if err != nil {
		return Config{}, fmt.Errorf("TX_RECOVERY_CONTROL_ENABLED must be true or false: %w", err)
	}

	bankAServiceToken := strings.TrimSpace(getEnv("BANK_A_SERVICE_TOKEN", os.Getenv("TX_BANK_A_SERVICE_TOKEN")))
	bankBServiceToken := strings.TrimSpace(getEnv("BANK_B_SERVICE_TOKEN", os.Getenv("TX_BANK_B_SERVICE_TOKEN")))

	migrationsDir := getEnv("TX_MIGRATIONS_DIR", "migrations")

	cfg := Config{
		Address:                   getEnv("APP_ADDR", ":8080"),
		DatabaseURL:               getEnv("DATABASE_URL", ""),
		JWTSecret:                 os.Getenv("JWT_SECRET"),
		JWTIssuer:                 getEnv("JWT_ISSUER", "transactx-api"),
		JWTLifetime:               jwtLifetime,
		DefaultBankCode:           getEnv("DEFAULT_BANK_CODE", "BANK-A"),
		DevelopmentMode:           developmentMode,
		BankAURL:                  strings.TrimSpace(os.Getenv("BANK_A_URL")),
		BankACode:                 strings.TrimSpace(getEnv("BANK_A_CODE", "BANK-A")),
		BankBURL:                  strings.TrimSpace(os.Getenv("BANK_B_URL")),
		BankBCode:                 strings.TrimSpace(getEnv("BANK_B_CODE", "BANK-B")),
		SimulationMode:            simulationMode,
		ParticipantProvisioning:   participantProvisioning,
		CORSAllowedOrigins:        corsAllowedOrigins,
		RoutingMode:               routingMode,
		RoutingStaticBaseline:     routingStaticBaseline,
		ExecutionTargets:          executionTargets,
		CircuitFailureThreshold:   circuitFailureThreshold,
		CircuitTimeoutThreshold:   circuitTimeoutThreshold,
		CircuitRollingWindow:      circuitRollingWindow,
		CircuitOpenCooldown:       circuitOpenCooldown,
		CircuitHalfOpenProbeLimit: circuitHalfOpenProbeLimit,
		CircuitSuccessThreshold:   circuitSuccessThreshold,
		CircuitRestorationSteps:   circuitRestorationSteps,
		CircuitSuccessPolicy:      circuitSuccessPolicy,
		DBMaxConns:                dbMaxConns,
		PaymentConcurrency:        paymentConcurrency,
		MigrationsDir:             migrationsDir,
		RecoveryEnabled:           recoveryEnabled,
		RecoveryConcurrency:       recoveryConcurrency,
		RecoveryStaleAfter:        recoveryStaleAfter,
		RecoveryScanInterval:      recoveryScanInterval,
		RecoveryLease:             recoveryLease,
		RecoveryHeartbeat:         recoveryHeartbeat,
		RecoveryAttemptTimeout:    recoveryAttemptTimeout,
		RecoveryMaxAttempts:       recoveryMaxAttempts,
		WorkerJobFamilies:         workerJobFamilies,
		WorkerLabel:               workerLabel,
		BuildSHA:                  buildSHA,
		AllowRegistration:         allowRegistration,
		PublicDemoAuth:            publicDemoAuth,
		GoogleOAuthEnabled:        googleEnabled,
		GoogleOAuth:               googleConfig,
		GeminiEnabled:             geminiEnabled,
		GeminiAPIKey:              os.Getenv("GEMINI_API_KEY"),
		GeminiModel:               os.Getenv("GEMINI_MODEL"),
		GeminiProvider:            os.Getenv("GEMINI_PROVIDER"),
		GeminiProjectID:           os.Getenv("GEMINI_PROJECT_ID"),
		GeminiOwnerReview:         os.Getenv("TX_GEMINI_OWNER_REVIEW"),
		ChaosEnabled:              chaosEnabled,
		RecoveryControlEnabled:    recoveryControlEnabled,
		BankAServiceToken:         bankAServiceToken,
		BankBServiceToken:         bankBServiceToken,
	}
	if !developmentMode && len([]byte(cfg.JWTSecret)) < 32 {
		return Config{}, errors.New("JWT_SECRET must contain at least 32 bytes outside development mode")
	}
	if googleEnabled && !slices.Contains(cfg.CORSAllowedOrigins, googleConfig.FrontendOrigin) {
		return Config{}, errors.New("OAuth frontend must be in exact CORS_ALLOWED_ORIGINS")
	}
	if !developmentMode {
		if cfg.BankAURL != "" && cfg.BankAServiceToken == "" {
			return Config{}, errors.New("BANK_A_SERVICE_TOKEN is required outside development mode when BANK_A_URL is configured")
		}
		if cfg.BankBURL != "" && cfg.BankBServiceToken == "" {
			return Config{}, errors.New("BANK_B_SERVICE_TOKEN is required outside development mode when BANK_B_URL is configured")
		}
	}
	if participantProvisioning && cfg.DefaultBankCode != cfg.BankACode && cfg.DefaultBankCode != cfg.BankBCode {
		return Config{}, fmt.Errorf("DEFAULT_BANK_CODE must match BANK_A_CODE or BANK_B_CODE when participant provisioning is enabled")
	}
	if cfg.BankACode == "" || cfg.BankBCode == "" || cfg.BankACode == cfg.BankBCode {
		return Config{}, errors.New("BANK_A_CODE and BANK_B_CODE must be non-empty and distinct")
	}
	if err := validateOptionalHTTPURL("BANK_A_URL", cfg.BankAURL); err != nil {
		return Config{}, err
	}
	if err := validateOptionalHTTPURL("BANK_B_URL", cfg.BankBURL); err != nil {
		return Config{}, err
	}
	return cfg, nil
}

func validateOptionalHTTPURL(name, value string) error {
	if value == "" {
		return nil
	}
	parsed, err := url.Parse(value)
	if err != nil || (parsed.Scheme != "http" && parsed.Scheme != "https") || parsed.Host == "" || parsed.User != nil || parsed.RawQuery != "" || parsed.Fragment != "" {
		return fmt.Errorf("%s must be an http or https base URL without credentials, query, or fragment", name)
	}
	return nil
}

func parseAllowedOrigins(raw string) ([]string, error) {
	seen := make(map[string]bool)
	var origins []string
	for _, value := range strings.Split(raw, ",") {
		origin := strings.TrimSpace(value)
		if origin == "" {
			continue
		}
		if origin == "*" {
			return nil, errors.New("CORS_ALLOWED_ORIGINS cannot contain wildcard origins")
		}
		parsed, err := url.Parse(origin)
		if err != nil || (parsed.Scheme != "http" && parsed.Scheme != "https") || parsed.Host == "" || parsed.Path != "" || parsed.RawQuery != "" || parsed.Fragment != "" {
			return nil, fmt.Errorf("CORS_ALLOWED_ORIGINS contains invalid origin %q", origin)
		}
		origin = strings.TrimSuffix(origin, "/")
		if !seen[origin] {
			seen[origin] = true
			origins = append(origins, origin)
		}
	}
	if len(origins) == 0 {
		return nil, errors.New("CORS_ALLOWED_ORIGINS must contain at least one origin")
	}
	return origins, nil
}

func ParseExecutionTargetConfig(raw string) ([]ExecutionTargetConfig, error) {
	trimmed := strings.TrimSpace(raw)
	if trimmed == "" {
		return nil, nil
	}

	if strings.HasPrefix(trimmed, "[") || strings.HasPrefix(trimmed, "{") {
		if strings.HasPrefix(trimmed, "{") {
			var single ExecutionTargetConfig
			if err := json.Unmarshal([]byte(trimmed), &single); err != nil {
				return nil, fmt.Errorf("failed to parse execution target JSON object: %w", err)
			}
			if err := validateExecutionTargetConfig(single); err != nil {
				return nil, err
			}
			return []ExecutionTargetConfig{single}, nil
		}
		var list []ExecutionTargetConfig
		if err := json.Unmarshal([]byte(trimmed), &list); err != nil {
			return nil, fmt.Errorf("failed to parse execution targets JSON array: %w", err)
		}
		if len(list) == 0 {
			return nil, errors.New("execution targets JSON array cannot be empty")
		}
		for i, item := range list {
			if err := validateExecutionTargetConfig(item); err != nil {
				return nil, fmt.Errorf("target[%d] invalid: %w", i, err)
			}
		}
		return list, nil
	}

	// Delimited format: entries separated by ';'
	entries := strings.Split(trimmed, ";")
	result := make([]ExecutionTargetConfig, 0, len(entries))
	for _, entry := range entries {
		entry = strings.TrimSpace(entry)
		if entry == "" {
			continue
		}
		var target ExecutionTargetConfig
		if strings.Contains(entry, "|") {
			parts := strings.Split(entry, "|")
			if len(parts) < 5 {
				return nil, fmt.Errorf("malformed delimited target config (expected at least 5 pipe-separated fields): %q", entry)
			}
			target.CandidateID = strings.TrimSpace(parts[0])
			target.ExecutionTargetID = strings.TrimSpace(parts[1])
			target.SourceBank = strings.TrimSpace(parts[2])
			target.DestinationBank = strings.TrimSpace(parts[3])
			target.Endpoint = strings.TrimSpace(parts[4])
			if len(parts) >= 6 {
				target.SourceEndpoint = strings.TrimSpace(parts[5])
			}
			if len(parts) >= 7 {
				target.DestinationEndpoint = strings.TrimSpace(parts[6])
			}
		} else {
			parts := strings.Split(entry, ":")
			if len(parts) < 5 {
				return nil, fmt.Errorf("malformed delimited target config (expected candidate:target:sourceBank:destBank:endpoint): %q", entry)
			}
			target.CandidateID = strings.TrimSpace(parts[0])
			target.ExecutionTargetID = strings.TrimSpace(parts[1])
			target.SourceBank = strings.TrimSpace(parts[2])
			target.DestinationBank = strings.TrimSpace(parts[3])
			target.Endpoint = strings.TrimSpace(strings.Join(parts[4:], ":"))
		}
		if err := validateExecutionTargetConfig(target); err != nil {
			return nil, err
		}
		result = append(result, target)
	}
	if len(result) == 0 {
		return nil, errors.New("no valid execution targets found in configuration")
	}
	return result, nil
}

func validateExecutionTargetConfig(item ExecutionTargetConfig) error {
	if strings.TrimSpace(item.CandidateID) == "" {
		return errors.New("candidate_id is required")
	}
	if strings.TrimSpace(item.ExecutionTargetID) == "" {
		return errors.New("execution_target_id is required")
	}
	if strings.TrimSpace(item.SourceBank) == "" {
		return errors.New("source_bank is required")
	}
	if strings.TrimSpace(item.DestinationBank) == "" {
		return errors.New("destination_bank is required")
	}
	endpoint := strings.TrimSpace(item.Endpoint)
	if endpoint == "" {
		return errors.New("endpoint (health target endpoint) is required")
	}
	if err := validateExecutionTargetURL("endpoint", endpoint); err != nil {
		return err
	}

	sourceEndpoint := strings.TrimSpace(item.SourceEndpoint)
	if sourceEndpoint != "" {
		if err := validateExecutionTargetURL("source_endpoint", sourceEndpoint); err != nil {
			return err
		}
	}

	destEndpoint := strings.TrimSpace(item.DestinationEndpoint)
	if destEndpoint != "" {
		if err := validateExecutionTargetURL("destination_endpoint", destEndpoint); err != nil {
			return err
		}
	}
	return nil
}

func validateExecutionTargetURL(field, raw string) error {
	u, err := url.Parse(raw)
	if err != nil || u.Host == "" || u.Hostname() == "" || u.User != nil || u.RawQuery != "" || u.Fragment != "" {
		return fmt.Errorf("invalid %s URL %q: must be an http/https URL without credentials, query, or fragment", field, raw)
	}
	scheme := strings.ToLower(u.Scheme)
	if scheme != "http" && scheme != "https" {
		return fmt.Errorf("invalid %s URL %q: unsupported scheme %q", field, raw, u.Scheme)
	}
	if scheme != "https" && !isLoopbackHost(u.Hostname()) {
		return fmt.Errorf("%s URL %q must use https for non-loopback host %q", field, raw, u.Hostname())
	}
	return nil
}

func isLoopbackHost(host string) bool {
	if strings.EqualFold(host, "localhost") {
		return true
	}
	addr, err := netip.ParseAddr(host)
	return err == nil && addr.IsLoopback()
}

func firstNonEmpty(values ...string) string {
	for _, v := range values {
		if strings.TrimSpace(v) != "" {
			return strings.TrimSpace(v)
		}
	}
	return ""
}

func getEnv(key, fallback string) string {
	value := os.Getenv(key)
	if value == "" {
		return fallback
	}
	return value
}
