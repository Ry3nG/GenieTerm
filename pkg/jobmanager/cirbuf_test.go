// Copyright 2026, Command Line Inc.
// SPDX-License-Identifier: Apache-2.0

package jobmanager

import (
	"bytes"
	"math/rand"
	"testing"
)

func TestCirBufAgainstSlice(t *testing.T) {
	rng := rand.New(rand.NewSource(123))
	cb := MakeCirBuf(17, true)
	var want []byte
	var total int64
	window, syncMode := 17, true
	for i := 0; i < 10000; i++ {
		switch rng.Intn(3) {
		case 0:
			data := make([]byte, rng.Intn(60))
			rng.Read(data)
			n, wait := cb.WriteAvailable(data)
			expected := len(data)
			if syncMode {
				expected = min(expected, max(0, window-len(want)))
			}
			if n != expected {
				t.Fatalf("write %d: got %d want %d", i, n, expected)
			}
			total += int64(n)
			want = append(want, data[:n]...)
			if !syncMode && len(want) > window {
				want = want[len(want)-window:]
			}
			if wait != nil {
				if n != 0 || !syncMode {
					t.Fatal("unexpected blocked write")
				}
				cb.SetEffectiveWindow(false, window)
				syncMode = false
				if len(want) > window {
					want = want[len(want)-window:]
				}
				select {
				case <-wait:
				default:
					t.Fatal("writer not awakened")
				}
			}
		case 1:
			n := rng.Intn(len(want) + 1)
			if err := cb.Consume(n); err != nil {
				t.Fatal(err)
			}
			want = want[n:]
		case 2:
			syncMode = rng.Intn(2) == 0
			window = rng.Intn(17) + 1
			cb.SetEffectiveWindow(syncMode, window)
			if !syncMode && len(want) > window {
				want = want[len(want)-window:]
			}
		}
		if cb.Size() != len(want) || cb.TotalSize() != total || cb.HeadPos() != total-int64(len(want)) {
			t.Fatalf("positions at step %d", i)
		}
		for offset := 0; offset <= len(want); offset++ {
			got := make([]byte, 30)
			n := cb.PeekDataAt(offset, got)
			if !bytes.Equal(got[:n], want[offset:]) {
				t.Fatalf("peek step=%d offset=%d got=%q want=%q", i, offset, got[:n], want[offset:])
			}
		}
	}
}

func TestCirBufWrapGrowAndReconnect(t *testing.T) {
	cb := MakeCirBuf(CirBufSize, true)
	initial := len(cb.buf)
	if initial != MaxPacketSize {
		t.Fatalf("new session allocated %d bytes", initial)
	}
	// Grow from a wrapped buffer containing two nonempty fragments.
	prefix := bytes.Repeat([]byte("x"), initial)
	cb.WriteAvailable(prefix)
	if err := cb.Consume(initial - 7); err != nil {
		t.Fatal(err)
	}
	cb.WriteAvailable([]byte("wrapped"))
	body := bytes.Repeat([]byte("y"), initial)
	if n, wait := cb.WriteAvailable(body); n != len(body) || wait != nil {
		t.Fatal("allocation constrained the connected window")
	}
	want := append([]byte("xxxxxxxwrapped"), body...)
	got := make([]byte, len(want))
	if n := cb.PeekData(got); n != len(got) || !bytes.Equal(got, want) || cb.HeadPos() != int64(initial-7) {
		t.Fatal("growth lost or reordered unacknowledged bytes")
	}
	// Wrap again and reduce the window before the physical ring has grown to
	// its full size. Async truncation must wrap at the current capacity.
	if err := cb.Consume(initial); err != nil {
		t.Fatal(err)
	}
	cb.WriteAvailable(body)
	cb.SetEffectiveWindow(false, 11)
	if n := cb.PeekData(got); n != 11 || !bytes.Equal(got[:n], body[:11]) {
		t.Fatal("lost tail when reducing the window")
	}
	// An oversized offline write must retain the entire 2 MiB suffix.
	cb.SetEffectiveWindow(false, CirBufSize)
	burst := make([]byte, CirBufSize+17)
	rand.New(rand.NewSource(123)).Read(burst)
	cb.WriteAvailable(burst)
	cb.SetEffectiveWindow(true, 1)
	total := 3*initial + len("wrapped") + len(burst)
	if cb.TotalSize() != int64(total) || cb.HeadPos() != int64(total-CirBufSize) {
		t.Fatal("unexpected replay range")
	}
	got = make([]byte, CirBufSize)
	if n := cb.PeekData(got); n != CirBufSize || !bytes.Equal(got, burst[17:]) {
		t.Fatal("lost data after reconnect")
	}
}

// Model an interactive SSH session sending 2 MiB over many small bursts,
// each consumed after the receiver acknowledges it.
func BenchmarkInteractiveJobRing(b *testing.B) {
	chunk := make([]byte, 4096)
	for _, name := range []string{"FixedSize", "GrowOnDemand"} {
		b.Run(name, func(b *testing.B) {
			b.ReportAllocs()
			var size int
			for b.Loop() {
				var cb *CirBuf
				if name == "FixedSize" {
					cb = &CirBuf{buf: make([]byte, CirBufSize), maxSize: CirBufSize, syncMode: true,
						waiterChan: make(chan chan struct{}, 1), windowSize: CirBufSize}
				} else {
					cb = MakeCirBuf(CirBufSize, true)
				}
				for range CirBufSize / len(chunk) {
					cb.WriteAvailable(chunk)
					if err := cb.Consume(len(chunk)); err != nil {
						b.Fatal(err)
					}
				}
				size = len(cb.buf)
			}
			b.ReportMetric(float64(size), "ring-B/session")
		})
	}
}
