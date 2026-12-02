// Copyright 2026, GenieTerm
// SPDX-License-Identifier: Apache-2.0

package wshutil

import (
	"context"
	"testing"

	"github.com/Ry3nG/GenieTerm/pkg/wshrpc"
)

func TestOneWayPacketsHaveIndependentLifetimes(t *testing.T) {
	rpc := MakeWshRpcWithChannels(nil, make(chan []byte, 2), wshrpc.RpcContext{}, nil, "test")
	defer close(rpc.InputCh)
	opts := &wshrpc.RpcOpts{NoResponse: true}
	first, err := rpc.SendComplexRequest("streamdata", nil, opts)
	if err != nil {
		t.Fatal(err)
	}
	defer first.finalize()
	second, err := rpc.SendComplexRequest("streamdataack", nil, opts)
	if err != nil {
		t.Fatal(err)
	}
	defer second.finalize()

	// Simulate delayed cleanup of the first send after the second has started.
	rpc.unregisterRpc(first.reqId, context.Canceled)
	if err := second.Context().Err(); err != nil {
		t.Fatalf("the previous packet canceled the next send: %v", err)
	}
	if second.reqId != "" || !second.ResponseDone() {
		t.Fatal("one-way packet expects a response")
	}
	if _, err := second.NextResponse(); err == nil {
		t.Fatal("one-way packet returned a response")
	}
}
