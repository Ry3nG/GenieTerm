---
name: wps-events
description: Guide for working with GenieTerm's WPS (Wave PubSub) event system. Use when implementing new event types, publishing events, subscribing to events, or adding asynchronous communication between components.
---

# Adding a GenieTerm WPS event

Declare the event name and payload alongside the existing events in `pkg/wps/wpstypes.go`. Follow the existing registry and payload declarations in `pkg/tsgen/tsgenevent.go` when adding a public event type. Publish through the WPS broker after the state change succeeds, using the object scope consumed by subscribers.

The native client receives events in `native/macos/waveclient.swift`. Workspace event handling lives in `native/macos/workspace.swift`. Match the subscription scope to the publisher, and release any view-specific subscription when its owner closes.

Run `go test ./pkg/wps/... ./pkg/tsgen/...` and exercise the affected client via `task test`.
