// Copyright 2026, GenieTerm. Apache-2.0.

package web

import (
	"encoding/json"
	"testing"
	"time"
)

func TestForwardRPCOutputStopsWhenWriterExits(t *testing.T) {
	input := make(chan []byte)
	output := make(chan any, 1)
	closed := make(chan any)
	done := make(chan struct{})
	go func() {
		defer close(done)
		forwardRPCOutput(input, output, closed)
	}()
	input <- []byte(`{"seq":1}`)
	// The first event filled the queue. Waiting for receipt of the second
	// event guarantees the relay is blocked on output, even without sleeps.
	input <- []byte(`{"seq":2}`)
	close(closed)
	select {
	case <-done:
	case <-time.After(time.Second):
		t.Fatal("disconnected socket retained its queues")
	}
	payload, err := json.Marshal(<-output)
	if err != nil || string(payload) != `{"data":{"seq":1},"eventtype":"rpc"}` {
		t.Fatalf("invalid forwarded event: %s, %v", payload, err)
	}
}
