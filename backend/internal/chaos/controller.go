package chaos

import (
	"context"
	"errors"
	"fmt"
	"strings"
	"sync"
	"time"

	"github.com/google/uuid"
)

var (
	ErrUnauthorized = errors.New("unauthorized: chaos operations require OPS_ADMIN role")
)

// IsExpired reports whether a scenario has expired at the given time.
// The unified boundary everywhere is: expires_at <= now => EXPIRED.
func IsExpired(now, expiresAt time.Time) bool {
	return !now.Before(expiresAt)
}

func isExpired(now, expiresAt time.Time) bool {
	return IsExpired(now, expiresAt)
}

type TargetValidator func(targetID string) bool

// BuildTargetValidator builds a TargetValidator strictly from configured health and execution target IDs.
// It explicitly excludes bank ownership codes (e.g. BANK-A, BANK-B, sourceBankID, destinationBankID)
// so that bank ownership identifiers are never automatically accepted as chaos targets unless
// explicitly configured as a genuine executionTargetID.
func BuildTargetValidator(healthTargetIDs []string, executionTargetIDs []string, bankOwnershipCodes ...string) TargetValidator {
	bankSet := make(map[string]bool)
	for _, code := range bankOwnershipCodes {
		trimmed := strings.TrimSpace(code)
		if trimmed != "" {
			bankSet[trimmed] = true
		}
	}

	valid := make(map[string]bool)
	// 1. Genuine configured execution target IDs are always valid targets.
	for _, id := range executionTargetIDs {
		trimmed := strings.TrimSpace(id)
		if trimmed != "" {
			valid[trimmed] = true
		}
	}

	// 2. Explicitly configured health target IDs are valid ONLY if they are not bank ownership codes,
	//    unless explicitly registered as a genuine execution target ID.
	for _, id := range healthTargetIDs {
		trimmed := strings.TrimSpace(id)
		if trimmed != "" && (!bankSet[trimmed] || valid[trimmed]) {
			valid[trimmed] = true
		}
	}

	return func(targetID string) bool {
		return valid[strings.TrimSpace(targetID)]
	}
}

type Controller struct {
	mu                sync.RWMutex
	repo              Repository
	activeByTarget    map[string]*ChaosScenario
	scenariosByID     map[string]*ChaosScenario
	targetInvocations map[string]int // tracks deterministic drop counts per target/scenario
	nowFunc           func() time.Time
	sleepFunc         func(ctx context.Context, d time.Duration) error
	targetValidator   TargetValidator
}

func NewController(repo Repository) *Controller {
	c := &Controller{
		repo:              repo,
		activeByTarget:    make(map[string]*ChaosScenario),
		scenariosByID:     make(map[string]*ChaosScenario),
		targetInvocations: make(map[string]int),
		nowFunc:           time.Now,
		sleepFunc: func(ctx context.Context, d time.Duration) error {
			if d <= 0 {
				return nil
			}
			timer := time.NewTimer(d)
			defer timer.Stop()
			select {
			case <-ctx.Done():
				return ctx.Err()
			case <-timer.C:
				return nil
			}
		},
	}
	return c
}

func (c *Controller) SetNowFunc(fn func() time.Time) {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.nowFunc = fn
}

func (c *Controller) SetSleepFunc(fn func(ctx context.Context, d time.Duration) error) {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.sleepFunc = fn
}

func (c *Controller) SetTargetValidator(v TargetValidator) {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.targetValidator = v
}

func (c *Controller) now() time.Time {
	c.mu.RLock()
	fn := c.nowFunc
	c.mu.RUnlock()
	if fn != nil {
		return fn()
	}
	return time.Now()
}

func (c *Controller) sleep(ctx context.Context, d time.Duration) error {
	c.mu.RLock()
	fn := c.sleepFunc
	c.mu.RUnlock()
	if fn != nil {
		return fn(ctx, d)
	}
	if d <= 0 {
		return nil
	}
	select {
	case <-ctx.Done():
		return ctx.Err()
	case <-time.After(d):
		return nil
	}
}

func (c *Controller) verifyRole(actorRole string) error {
	if actorRole != "OPS_ADMIN" {
		return ErrUnauthorized
	}
	return nil
}

// Hydrate loads active scenarios from durable storage, finalizes any expired rows,
// and hydrates unexpired active scenarios into memory.
func (c *Controller) Hydrate(ctx context.Context) error {
	if c.repo == nil {
		return nil
	}
	now := c.now()
	scenarios, err := c.repo.ListActiveScenarios(ctx, now)
	if err != nil {
		return err
	}

	c.mu.Lock()
	defer c.mu.Unlock()

	for _, s := range scenarios {
		sc := s
		if isExpired(now, sc.ExpiresAt) {
			if _, err := c.expireLocked(ctx, &sc, now); err != nil {
				return err
			}
		} else {
			c.activeByTarget[sc.TargetID] = &sc
			c.scenariosByID[sc.ScenarioID] = &sc
		}
	}
	return nil
}

func (c *Controller) Start(ctx context.Context, req StartRequest, actorID, actorRole string) (*ChaosScenario, error) {
	if err := c.verifyRole(actorRole); err != nil {
		return nil, err
	}

	if err := req.Validate(); err != nil {
		return nil, err
	}

	// Validate target ID against configured runtime registry
	c.mu.RLock()
	validator := c.targetValidator
	c.mu.RUnlock()
	if validator != nil && !validator(req.TargetID) {
		return nil, fmt.Errorf("%w: target %q is not a configured execution or health target", ErrTargetNotFound, req.TargetID)
	}

	// Normalize alias types
	if req.Type == ScenarioTypeTransient || req.Type == ScenarioTypeMessageDrop {
		req.Type = ScenarioTypeTransientDrop
	}

	now := c.now()
	duration := time.Duration(req.Parameters.DurationMs) * time.Millisecond
	expiresAt := now.Add(duration)

	c.mu.Lock()
	defer c.mu.Unlock()

	// 1. Check in-memory active scenario
	if existing, ok := c.activeByTarget[req.TargetID]; ok {
		if isExpired(now, existing.ExpiresAt) {
			if _, err := c.expireLocked(ctx, existing, now); err != nil {
				return nil, err
			}
		} else if existing.Active {
			return nil, fmt.Errorf("%w: target %s has active scenario %s", ErrTargetConflict, req.TargetID, existing.ScenarioID)
		}
	}

	// 2. Check DB active scenario if not found in memory (e.g. after restart)
	if c.repo != nil {
		for {
			dbActive, err := c.repo.GetActiveScenarioByTarget(ctx, req.TargetID, now)
			if err != nil {
				if !errors.Is(err, ErrScenarioNotFound) {
					// Any real DB error or ErrRepoUnavailable MUST fail START
					return nil, fmt.Errorf("failed to verify active scenario state in repository: %w", err)
				}
				break
			}
			if dbActive == nil || !dbActive.Active {
				break
			}
			if isExpired(now, dbActive.ExpiresAt) {
				if _, err := c.expireLocked(ctx, dbActive, now); err != nil {
					return nil, err
				}
			} else {
				return nil, fmt.Errorf("%w: target %s has active scenario %s in storage", ErrTargetConflict, req.TargetID, dbActive.ScenarioID)
			}
		}
	}

	scenario := &ChaosScenario{
		ID:         uuid.New(),
		ScenarioID: req.ScenarioID,
		Type:       req.Type,
		TargetID:   req.TargetID,
		Parameters: req.Parameters,
		StartedAt:  now,
		ExpiresAt:  expiresAt,
		Active:     true,
		Mode:       ExecutionModeSimulation,
		CreatedBy:  actorID,
		CreatedAt:  now,
		UpdatedAt:  now,
	}

	event := ChaosEvent{
		ScenarioID: scenario.ScenarioID,
		EventType:  EventTypeChaosStarted,
		TargetID:   scenario.TargetID,
		FaultType:  string(scenario.Type),
		ActorID:    actorID,
		ActorRole:  actorRole,
		Parameters: map[string]any{
			"durationMs":   req.Parameters.DurationMs,
			"latencyMs":    req.Parameters.LatencyMs,
			"dropCount":    req.Parameters.DropCount,
			"dropRate":     req.Parameters.DropRate,
			"errorMessage": req.Parameters.ErrorMessage,
		},
		Details: map[string]any{
			"mode":      ExecutionModeSimulation,
			"expiresAt": expiresAt.Format(time.RFC3339),
		},
		OccurredAt: now,
	}

	// Persist atomically before updating in-memory state
	if c.repo != nil {
		if err := c.repo.CreateScenarioWithEvent(ctx, *scenario, event); err != nil {
			return nil, fmt.Errorf("failed to persist chaos scenario: %w", err)
		}
	}

	// Update in-memory registry ONLY after successful persistence
	c.activeByTarget[req.TargetID] = scenario
	c.scenariosByID[scenario.ScenarioID] = scenario
	c.targetInvocations[scenario.ScenarioID] = 0

	copyScenario := *scenario
	return &copyScenario, nil
}

func (c *Controller) Stop(ctx context.Context, scenarioID string, actorID, actorRole string) (*ChaosScenario, error) {
	if err := c.verifyRole(actorRole); err != nil {
		return nil, err
	}

	if scenarioID == "" {
		return nil, ErrInvalidScenarioID
	}

	now := c.now()
	c.mu.Lock()
	defer c.mu.Unlock()

	scenario, ok := c.scenariosByID[scenarioID]
	if !ok {
		if c.repo != nil {
			persisted, err := c.repo.GetScenario(ctx, scenarioID)
			if err != nil {
				return nil, err
			}
			scenario = persisted
			c.scenariosByID[scenarioID] = scenario
		}
	}

	if scenario == nil {
		return nil, ErrScenarioNotFound
	}

	// Repeated stop is safe and idempotent
	if !scenario.Active {
		copyScenario := *scenario
		return &copyScenario, nil
	}

	// Check if already expired (exact boundary expires_at <= now); if so, finalize as expired rather than stopped
	if isExpired(now, scenario.ExpiresAt) {
		if _, err := c.expireLocked(ctx, scenario, now); err != nil {
			return nil, err
		}
		copyScenario := *scenario
		return &copyScenario, nil
	}

	stoppedScenario := *scenario
	stoppedScenario.Active = false
	stoppedScenario.StoppedAt = &now
	stoppedScenario.StoppedBy = &actorID
	stoppedScenario.UpdatedAt = now

	event := ChaosEvent{
		ScenarioID: scenario.ScenarioID,
		EventType:  EventTypeChaosStopped,
		TargetID:   scenario.TargetID,
		FaultType:  string(scenario.Type),
		ActorID:    actorID,
		ActorRole:  actorRole,
		Details: map[string]any{
			"stoppedAt": now.Format(time.RFC3339),
		},
		OccurredAt: now,
	}

	// Persist atomically before updating in-memory state
	if c.repo != nil {
		if err := c.repo.UpdateScenarioWithEvent(ctx, stoppedScenario, event); err != nil {
			return nil, fmt.Errorf("failed to persist scenario stop: %w", err)
		}
	}

	*scenario = stoppedScenario
	delete(c.activeByTarget, scenario.TargetID)

	copyScenario := *scenario
	return &copyScenario, nil
}

func (c *Controller) Reset(ctx context.Context, targetID string, actorID, actorRole string) error {
	if err := c.verifyRole(actorRole); err != nil {
		return err
	}

	now := c.now()
	c.mu.Lock()
	defer c.mu.Unlock()

	// Persist reset in DB for all active scenarios matching target (or all active)
	if c.repo != nil {
		resetList, err := c.repo.ResetScenarios(ctx, targetID, now, actorID, actorID, actorRole)
		if err != nil {
			return fmt.Errorf("failed to persist chaos reset: %w", err)
		}
		for _, s := range resetList {
			if existing, ok := c.scenariosByID[s.ScenarioID]; ok {
				existing.Active = false
				existing.StoppedAt = s.StoppedAt
				existing.StoppedBy = s.StoppedBy
				existing.UpdatedAt = now
			}
		}
	}

	// Clear memory state
	if targetID != "" {
		if s, ok := c.activeByTarget[targetID]; ok {
			s.Active = false
			if isExpired(now, s.ExpiresAt) {
				exp := s.ExpiresAt
				s.StoppedAt = &exp
				systemActor := "SYSTEM_AUTO_EXPIRY"
				s.StoppedBy = &systemActor
			} else {
				s.StoppedAt = &now
				s.StoppedBy = &actorID
			}
			s.UpdatedAt = now
			delete(c.activeByTarget, targetID)
		}
	} else {
		for tid, s := range c.activeByTarget {
			s.Active = false
			if isExpired(now, s.ExpiresAt) {
				exp := s.ExpiresAt
				s.StoppedAt = &exp
				systemActor := "SYSTEM_AUTO_EXPIRY"
				s.StoppedBy = &systemActor
			} else {
				s.StoppedAt = &now
				s.StoppedBy = &actorID
			}
			s.UpdatedAt = now
			delete(c.activeByTarget, tid)
		}
	}

	if targetID != "" {
		delete(c.targetInvocations, targetID)
	} else {
		c.targetInvocations = make(map[string]int)
	}
	return nil
}

func (c *Controller) GetScenario(ctx context.Context, scenarioID string) (*ChaosScenario, error) {
	now := c.now()
	c.mu.Lock()
	defer c.mu.Unlock()

	s, ok := c.scenariosByID[scenarioID]
	if !ok {
		if c.repo != nil {
			persisted, err := c.repo.GetScenario(ctx, scenarioID)
			if err != nil {
				return nil, err
			}
			s = persisted
			c.scenariosByID[scenarioID] = s
		} else {
			return nil, ErrScenarioNotFound
		}
	}

	if s.Active && isExpired(now, s.ExpiresAt) {
		if _, err := c.expireLocked(ctx, s, now); err != nil {
			return nil, err
		}
	}

	copyScenario := *s
	return &copyScenario, nil
}

func (c *Controller) ListScenarios(ctx context.Context, activeOnly bool) ([]ChaosScenario, error) {
	now := c.now()
	c.mu.Lock()
	defer c.mu.Unlock()

	// Expire any in-memory active scenarios that have passed expiresAt
	for _, s := range c.activeByTarget {
		if isExpired(now, s.ExpiresAt) {
			if _, err := c.expireLocked(ctx, s, now); err != nil {
				return nil, err
			}
		}
	}

	if c.repo != nil {
		return c.repo.ListScenarios(ctx, activeOnly, now, 50)
	}

	var results []ChaosScenario
	for _, s := range c.scenariosByID {
		if activeOnly && (!s.Active || isExpired(now, s.ExpiresAt)) {
			continue
		}
		results = append(results, *s)
	}
	return results, nil
}

// GetActiveFault returns the active scenario for the given target if present and not expired.
// If not found in memory (e.g. after restart), it queries persistent storage.
// If persistent storage queries fail, it returns an error to allow the caller to fail closed.
func (c *Controller) GetActiveFault(ctx context.Context, targetID string) (*ChaosScenario, bool, error) {
	now := c.now()
	c.mu.Lock()
	defer c.mu.Unlock()

	s, ok := c.activeByTarget[targetID]
	if !ok || !s.Active {
		// Attempt hydration / cache miss lookup from durable repository
		if c.repo != nil {
			for {
				dbScenario, err := c.repo.GetActiveScenarioByTarget(ctx, targetID, now)
				if err != nil {
					if errors.Is(err, ErrScenarioNotFound) {
						// Truly not found in DB
						return nil, false, nil
					}
					// DB error! Must NOT swallow DB error; fail closed.
					return nil, false, fmt.Errorf("failed to query active scenario from repository: %w", err)
				}
				if dbScenario == nil || !dbScenario.Active {
					break
				}
				if isExpired(now, dbScenario.ExpiresAt) {
					if _, err := c.expireLocked(ctx, dbScenario, now); err != nil {
						return nil, false, err
					}
					continue
				}
				c.activeByTarget[targetID] = dbScenario
				c.scenariosByID[dbScenario.ScenarioID] = dbScenario
				s = dbScenario
				ok = true
				break
			}
		}
	}

	if !ok || !s.Active {
		return nil, false, nil
	}

	if isExpired(now, s.ExpiresAt) {
		if _, err := c.expireLocked(ctx, s, now); err != nil {
			return nil, false, err
		}
		return nil, false, nil
	}

	copyScenario := *s
	return &copyScenario, true, nil
}

// CheckAndRecordInvocation returns whether a fault should be triggered on this invocation,
// handling drop counts deterministically.
func (c *Controller) CheckAndRecordInvocation(scenarioID string, params ScenarioParameters) bool {
	c.mu.Lock()
	defer c.mu.Unlock()

	if params.DropCount > 0 {
		count := c.targetInvocations[scenarioID]
		if count < params.DropCount {
			c.targetInvocations[scenarioID] = count + 1
			return true // drop this one
		}
		return false // past drop count, let through
	}

	// If DropRate is set or default drop all
	if params.DropRate > 0 {
		if params.DropRate >= 1.0 {
			return true
		}
		// For deterministic behavior without randomness, alternate or count
		count := c.targetInvocations[scenarioID]
		c.targetInvocations[scenarioID] = count + 1
		step := int(1.0 / params.DropRate)
		if step <= 1 || count%step == 0 {
			return true
		}
		return false
	}

	return true
}

func (c *Controller) expireLocked(ctx context.Context, s *ChaosScenario, now time.Time) (bool, error) {
	if !s.Active {
		return false, nil
	}

	if c.repo != nil {
		event := ChaosEvent{
			ScenarioID: s.ScenarioID,
			EventType:  EventTypeChaosExpired,
			TargetID:   s.TargetID,
			FaultType:  string(s.Type),
			ActorID:    "SYSTEM",
			ActorRole:  "SYSTEM",
			Details: map[string]any{
				"expiredAt": s.ExpiresAt.Format(time.RFC3339),
			},
			OccurredAt: s.ExpiresAt,
		}
		expired, err := c.repo.ExpireScenario(ctx, s.ScenarioID, now, event)
		if err != nil {
			return false, fmt.Errorf("failed to persist scenario expiry: %w", err)
		}
		// Deactivate in-memory state ONLY after successful persistence
		s.Active = false
		exp := s.ExpiresAt
		s.StoppedAt = &exp
		systemActor := "SYSTEM_AUTO_EXPIRY"
		s.StoppedBy = &systemActor
		s.UpdatedAt = now
		delete(c.activeByTarget, s.TargetID)
		if existing, ok := c.scenariosByID[s.ScenarioID]; ok {
			existing.Active = false
			existing.StoppedAt = &exp
			existing.StoppedBy = &systemActor
			existing.UpdatedAt = now
		} else {
			c.scenariosByID[s.ScenarioID] = s
		}
		return expired, nil
	}

	// In-memory mode (no repository configured)
	s.Active = false
	exp := s.ExpiresAt
	s.StoppedAt = &exp
	systemActor := "SYSTEM_AUTO_EXPIRY"
	s.StoppedBy = &systemActor
	s.UpdatedAt = now
	delete(c.activeByTarget, s.TargetID)
	if existing, ok := c.scenariosByID[s.ScenarioID]; ok {
		existing.Active = false
		existing.StoppedAt = &exp
		existing.StoppedBy = &systemActor
		existing.UpdatedAt = now
	} else {
		c.scenariosByID[s.ScenarioID] = s
	}
	return true, nil
}
