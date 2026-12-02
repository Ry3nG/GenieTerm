// Copyright 2026, GenieTerm. Apache-2.0.

package wps_test

import (
	"bytes"
	"encoding/base64"
	"encoding/json"
	"testing"

	"github.com/Ry3nG/GenieTerm/pkg/wps"
	"github.com/Ry3nG/GenieTerm/pkg/wshutil"
)

// The 1.7.3 wire representation, including the field order and empty strings.
type legacyFileEvent struct {
	ZoneId    string `json:"zoneid"`
	FileName  string `json:"filename"`
	FileOp    string `json:"fileop"`
	Data64    string `json:"data64"`
	Offset    int64  `json:"offset"`
	FileEpoch int64  `json:"fileepoch"`
}

func fileMessage(data []byte, op string, legacy bool) wshutil.RpcMessage {
	const id = "e87bafda-cce2-4906-a763-735579de0fc6"
	const offset = 1<<33 + 19
	var eventData any
	if legacy {
		eventData = &legacyFileEvent{id, "term", op, base64.StdEncoding.EncodeToString(data), offset, 2}
	} else {
		eventData = &wps.WSFileEventData{
			ZoneId: id, FileName: "term", FileOp: op, Data64: wps.FileEventBytes(data), Offset: offset, FileEpoch: 2,
		}
	}
	event := wps.WaveEvent{Event: wps.Event_BlockFile, Scopes: []string{"block:" + id}, Data: eventData}
	return wshutil.RpcMessage{Command: "eventrecv", Route: "tab:" + id, Data: event}
}

func TestFileEventWireFormat(t *testing.T) {
	for _, data := range [][]byte{nil, {}, {0}, {0, 255}, {0, 0x1b, 0xfa}, bytes.Repeat([]byte("🚀"), 16384)} {
		for _, op := range []string{wps.FileOp_Append, wps.FileOp_Truncate} {
			want, err := json.Marshal(fileMessage(data, op, true))
			if err != nil {
				t.Fatal(err)
			}
			got, err := json.Marshal(fileMessage(data, op, false))
			if err != nil || !bytes.Equal(got, want) {
				t.Fatalf("changed %s event with %d bytes: %v", op, len(data), err)
			}
		}
	}
}

// Include WebSocket envelope encoding, but no PTY, file IO or network time.
func BenchmarkFileEvent(b *testing.B) {
	data := make([]byte, 64*1024)
	for i := range data {
		data[i] = byte(i)
	}
	for _, name := range []string{"Preencoded", "Direct"} {
		b.Run(name, func(b *testing.B) {
			b.ReportAllocs()
			b.SetBytes(int64(len(data)))
			for b.Loop() {
				raw, err := json.Marshal(fileMessage(data, wps.FileOp_Append, name == "Preencoded"))
				if err != nil {
					b.Fatal(err)
				}
				_, err = json.Marshal(map[string]any{"data": json.RawMessage(raw), "eventtype": "rpc"})
				if err != nil {
					b.Fatal(err)
				}
			}
		})
	}
}
