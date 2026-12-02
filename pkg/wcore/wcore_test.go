// Copyright 2026, GenieTerm
// SPDX-License-Identifier: Apache-2.0

//go:build cgo

package wcore

import (
	"context"
	"os"
	"os/exec"
	"testing"
	"time"

	"github.com/Ry3nG/GenieTerm/pkg/wavebase"
	"github.com/Ry3nG/GenieTerm/pkg/waveobj"
	"github.com/Ry3nG/GenieTerm/pkg/wps"
	"github.com/Ry3nG/GenieTerm/pkg/wstore"
	"github.com/google/uuid"
)

type updateRecorder struct {
	events []wps.WaveEvent
}

func (r *updateRecorder) SendEvent(_ string, event wps.WaveEvent) {
	r.events = append(r.events, event)
}

func TestSendWaveObjUpdateMissingBlock(t *testing.T) {
	const homeEnv = "GENIETERM_TEST_WCORE_HOME"
	home := os.Getenv(homeEnv)
	if home == "" {
		// The workspace database and event broker are process-global.
		ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
		defer cancel()
		cmd := exec.CommandContext(ctx, os.Args[0], "-test.run=^TestSendWaveObjUpdateMissingBlock$")
		cmd.Env = append(os.Environ(), homeEnv+"="+t.TempDir())
		if output, err := cmd.CombinedOutput(); err != nil {
			t.Fatalf("workspace events: %v\n%s", err, output)
		}
		return
	}
	wavebase.DataHome_VarCache = home
	if err := wavebase.EnsureWaveDBDir(); err != nil {
		t.Fatal(err)
	}
	if err := wstore.InitWStore(); err != nil {
		t.Fatal(err)
	}
	recorder := &updateRecorder{}
	wps.Broker.SetClient(recorder)
	wps.Broker.Subscribe("test", wps.SubscriptionRequest{Event: wps.Event_WaveObjUpdate, AllScopes: true})

	// A tab close can remove the block before job detachment publishes its update.
	ref := waveobj.MakeORef(waveobj.OType_Block, uuid.NewString())
	SendWaveObjUpdate(ref)
	if len(recorder.events) != 0 {
		t.Fatal("published an update for a missing block")
	}
	if err := wstore.DBInsert(context.Background(), &waveobj.Block{OID: ref.OID}); err != nil {
		t.Fatal(err)
	}
	SendWaveObjUpdate(ref)
	if len(recorder.events) != 1 || recorder.events[0].Data.(waveobj.WaveObjUpdate).OID != ref.OID {
		t.Fatal("missing update for an existing block")
	}
}
