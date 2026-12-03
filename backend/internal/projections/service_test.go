package projections

import (
	"context"
	"errors"
	"testing"
	"time"

	"github.com/google/uuid"
	"github.com/transactx/backend/internal/outbox"
)

type stubOutboxStore struct {
	events map[uuid.UUID]*outbox.Event
	errs   map[uuid.UUID]error
}

func (s *stubOutboxStore) GetEvent(_ context.Context, id uuid.UUID) (*outbox.Event, error) {
	if err, ok := s.errs[id]; ok {
		return nil, err
	}
	return s.events[id], nil
}

func (s *stubOutboxStore) ListEventsByAggregate(context.Context, string, uuid.UUID) ([]*outbox.Event, error) {
	return nil, nil
}
func (s *stubOutboxStore) GetDelivery(context.Context, string, uuid.UUID) (*outbox.Delivery, error) {
	return nil, nil
}
func (s *stubOutboxStore) ListDeliveries(context.Context, string, string, int) ([]*outbox.Delivery, error) {
	return nil, nil
}
func (s *stubOutboxStore) CountPendingDeliveries(context.Context, string) (int64, error) {
	return 0, nil
}

type stubDispatcher struct {
	deliveries  []*outbox.Delivery
	quarantined []uuid.UUID
	failed      []uuid.UUID
	completed   []uuid.UUID
}

func (d *stubDispatcher) ClaimDueDeliveries(context.Context, string, string, int, time.Duration) ([]*outbox.Delivery, error) {
	return d.deliveries, nil
}

func (d *stubDispatcher) QuarantineDelivery(_ context.Context, _ string, eventID uuid.UUID, _ string, _ int64, _ string) (bool, error) {
	d.quarantined = append(d.quarantined, eventID)
	return true, nil
}

func (d *stubDispatcher) FailDelivery(_ context.Context, _ string, eventID uuid.UUID, _ string, _ int64, _ int, _ string, _ time.Time) (bool, error) {
	d.failed = append(d.failed, eventID)
	return true, nil
}

func (d *stubDispatcher) CompleteDelivery(_ context.Context, _ string, eventID uuid.UUID, _ string, _ int64) (bool, error) {
	d.completed = append(d.completed, eventID)
	return true, nil
}

type stubProjector struct{}

func (p *stubProjector) ProjectEvent(context.Context, *outbox.Event) (bool, error) {
	return false, nil
}

func TestProcessBatch_GetEventErrorFailsDeliveryWithoutStallingBatch(t *testing.T) {
	badEventID := uuid.New()
	missingEventID := uuid.New()
	goodEventID := uuid.New()

	dispatcher := &stubDispatcher{
		deliveries: []*outbox.Delivery{
			{ConsumerName: outbox.ConsumerOpsWorklist, EventID: badEventID, LeaseEpoch: 1, Attempts: 1},
			{ConsumerName: outbox.ConsumerOpsWorklist, EventID: missingEventID, LeaseEpoch: 1, Attempts: 1},
			{ConsumerName: outbox.ConsumerOpsWorklist, EventID: goodEventID, LeaseEpoch: 1, Attempts: 1},
		},
	}
	store := &stubOutboxStore{
		errs:   map[uuid.UUID]error{badEventID: errors.New("db read timeout")},
		events: map[uuid.UUID]*outbox.Event{goodEventID: {ID: goodEventID}},
	}
	svc := &Service{
		store:        store,
		dispatcher:   dispatcher,
		projector:    &stubProjector{},
		consumerName: outbox.ConsumerOpsWorklist,
	}

	processed, err := svc.ProcessBatch(context.Background(), "worker-test", 10)
	if err != nil {
		t.Fatalf("expected ProcessBatch not to stall on per-delivery GetEvent error, got %v", err)
	}
	if processed != 1 {
		t.Fatalf("expected 1 processed delivery after error and missing event, got %d", processed)
	}
	if len(dispatcher.failed) != 1 || dispatcher.failed[0] != badEventID {
		t.Fatalf("expected FailDelivery for %s, got %v", badEventID, dispatcher.failed)
	}
	if len(dispatcher.quarantined) != 1 || dispatcher.quarantined[0] != missingEventID {
		t.Fatalf("expected QuarantineDelivery for %s, got %v", missingEventID, dispatcher.quarantined)
	}
	if len(dispatcher.completed) != 1 || dispatcher.completed[0] != goodEventID {
		t.Fatalf("expected CompleteDelivery for %s, got %v", goodEventID, dispatcher.completed)
	}
}
