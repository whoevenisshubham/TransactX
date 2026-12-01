package app

import (
	"context"
	"testing"
	"time"

	"github.com/transactx/backend/internal/config"
)

func TestWorkerConcurrentRunStopIsRaceFree(t *testing.T) {
	w := NewWorker(&Environment{
		Config: config.Config{WorkerLabel: "test-worker"},
	})
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()

	done := make(chan error, 1)
	go func() {
		done <- w.Run(ctx)
	}()

	// Hammer Stop() concurrently while Run() initializes and blocks.
	for i := 0; i < 10; i++ {
		w.Stop()
		time.Sleep(time.Millisecond)
	}

	select {
	case err := <-done:
		if err != nil {
			t.Fatalf("Worker.Run returned unexpected error: %v", err)
		}
	case <-time.After(2 * time.Second):
		t.Fatal("Worker.Run did not exit after Stop")
	}
}
