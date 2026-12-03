<!-- Copyright 2026, GenieTerm. Apache-2.0. -->

# Performance

The [native benchmark methodology](native-terminal.md#benchmark-methodology) covers idle physical footprint, local PTY output and the optional display probe.

## Durable output path

```text
Remote shell PTY
  -> jobmanager.StreamManager (ring buffer, sequence numbers, flow control)
  -> wshrpc stream packets through the connection router
  -> streamclient.Reader in wavesrv
  -> jobcontroller: append job and attached-block files, publish blockfile
  -> WaveTerminal: reconcile file offsets and feed bytes to the Rust grid
```

The remote job manager owns the PTY independently of connserver. On Unix it creates a new session and ignores SIGHUP (`pkg/jobmanager/jobmanager_unix.go`). The local `pkg/jobcontroller/` persists job identity, manages attachment, and resumes streams after the connection returns. Surviving a disconnect does not imply unlimited output retention or survival of a host reboot.

`pkg/jobmanager/streammanager.go` uses a 2 MiB sender window and a 2 MiB circular buffer. The local receiver advertises 2 MiB through `DefaultStreamRwnd` in `pkg/jobcontroller/jobcontroller.go`. The sender obeys the smaller of its window and the receiver's advertised window, including zero-window pauses. Disconnected output is bounded by the ring, so reconnect can report a gap.

Payloads and PTY reads are at most 64 KiB. The first send after idle is immediate; subsequent short packets can coalesce for up to 4 ms. Full packets, the last available window bytes, and terminal EOF/error tails bypass that wait. `pkg/streamclient/streamreader.go` acknowledges received data immediately and advertises freed space as its consumer reads.

`jobcontroller.runOutputLoop()` appends each read under `jobStream.runIfCurrent()` in `pkg/jobcontroller/jobreconnect.go`. The same stream lock protects replacement and resume-position calculation. A superseded stream therefore cannot append after the replacement's starting offset was captured. Preserve this boundary when modifying output batching.

When reconnect detects a sequence gap, the local controller records missing bytes in the existing output-file metadata and includes that total in block job status. The durable-session indicator displays the gap without writing synthetic bytes into shell output. This works with older remote managers because it uses the existing connect sequence response.

Job input keeps the existing reorder queue. An input-write mutex preserves byte order without holding the job lifecycle lock across a blocked PTY write. Explicit control-only packets can resize or signal the job immediately while leaving a sequence placeholder; mixed input/control packets remain ordered. Unix job PTYs use a pollable descriptor so closing cancels blocked I/O. Ordinary Ctrl-C bytes remain ordered input, not an out-of-band signal. Already-running remote managers keep their old behavior until replaced.

ACKs confirm receipt, not persistence to filestore. A disconnect between receipt and append can lose already-acknowledged bytes; adding another local batching delay would enlarge that interval. `WaveTerminal` reconciles file offsets, fetches missing data, discards overlap, and checks file epochs so truncation does not mix old and new output.

## Compatibility and validation

A helper update leaves existing job managers running their previous binary. Larger packets and windows use the existing stream fields; a new sender must still honor an older receiver's 64 KiB advertised window. An older sender remains limited by its own window. The legacy-window test verifies current code with the old window size, not a deployed historical executable.

`pkg/jobmanager/throughput_test.go` joins production sender and reader implementations through delayed FIFO data/ACK links. It checks exact bytes and EOF for line and bulk workloads, idle echo, and recovery from a full legacy receive window. Wall-clock tests measure this in-process harness; virtual-time tests check protocol timing, not CPU throughput or end-to-end SSH/rendering performance.

Run from the repository root:

```sh
go test ./pkg/jobmanager -run 'TestDurable(Throughput|EchoLatency)$' -count=1 -v
go test ./pkg/jobmanager -run 'TestDurable(VirtualThroughput|DeterministicLink|LegacyReceiveWindow)$' -count=1 -v
```

The larger window increases queued data per session, including base64 and transport overhead. Many-session memory use and interactive latency under a saturated shared SSH transport need end-to-end measurement; the stream harness alone cannot establish those limits.
