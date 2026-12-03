---
name: add-rpc
description: Guide for adding new RPC calls to GenieTerm. Use when implementing new RPC commands, adding server-client communication methods, or extending the RPC interface with new functionality.
---

# Adding a GenieTerm RPC

Declare the command and its JSON request and response types in `pkg/wshrpc/wshrpctypes.go`. Follow the signature of an existing command with the same call or streaming semantics. Methods end in `Command` and receive a Go context.

Implement server commands in `pkg/wshrpc/wshserver/` and commands executed by the remote helper in `pkg/wshrpc/wshremote/`. For requests handled by the macOS client, follow the existing request dispatch through `native/macos/waveclient.swift`. Preserve routing, cancellation and error propagation across the boundary.

Run `task generate` to refresh the Go RPC client and review the generated diff. Exercise the command through its normal caller. Use the native loopback SSH tests for changes that cross the remote-helper boundary.
