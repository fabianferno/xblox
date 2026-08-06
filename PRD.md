# xblox PRD

## Product summary

xblox is a local service that turns an Xbox controller into a physical notification and approval device for coding agents. It makes agents noticeable away from the screen, while keeping every agent integration independent and explicit.

## Problem

Coding agents can finish, fail, or pause for approval while their operator is focused elsewhere. Desktop notifications are easy to miss; each agent's native approval flow differs. A controller already has tactile input and haptic output, but needs a dependable, agent-neutral bridge.

## Target user

A developer running one or more local coding agents—initially Codex and Claude Code—on a Mac with an Xbox controller nearby.

## Goals

- Signal high-value agent states with recognizable controller haptics.
- Turn A/B presses into an auditable approve/reject decision for the latest pending request.
- Let any agent integrate by sending and reading a small local HTTP protocol.
- Operate locally, with no cloud account, dashboard, or background telemetry.

## Non-goals for MVP

- Automating clicks or approvals inside Codex, Claude, or a browser.
- A graphical dashboard, mobile app, or remote network access.
- Reliable physical locomotion of the controller. Rumble-driven motion is an optional experiment, not a control path.
- Cross-platform controller drivers beyond macOS.

## User flow

1. The developer pairs an Xbox controller and launches `xblox`.
2. An agent adapter posts an `approval_required` event with a stable request ID.
3. xblox plays the approval haptic pattern and marks that request pending.
4. The developer presses `A` to approve or `B` to reject.
5. The adapter reads `/v1/decisions/:id` and performs its own supported action.

## Event vocabulary

| Type | Meaning | Haptic intent |
| --- | --- | --- |
| `approval_required` | A user decision is required | Two sharp pulses |
| `agent_started` | Work began | One light pulse |
| `agent_completed` | Work completed | Three light pulses |
| `agent_failed` | Work failed | Long low rumble |

## Technical design

- **Runtime:** Swift executable for macOS 13+.
- **Controller layer:** `GameController` discovers connected controllers and observes `A`/`B` input. `GCDeviceHaptics` plus `CoreHaptics` provides best-effort haptics where available.
- **Transport:** localhost-only HTTP on `127.0.0.1:8765`; JSON request and response bodies.
- **State:** in-memory for MVP. The latest pending request is the A/B target. Events and decisions receive timestamps.
- **Safety:** no LAN binding, no arbitrary command execution, and no agent/UI automation. A decision is data, never authority by itself.

## Acceptance criteria: MVP

- `swift run xblox` starts without external dependencies.
- `GET /health` returns service state and controller connection status.
- An `approval_required` event becomes pending and asks the haptics layer to play its pattern.
- A controller `A`/`B` press records approve/reject for the newest pending request.
- A local adapter can retrieve the decision by request ID.
- A missing or non-haptic controller degrades gracefully while preserving input and API behavior.

## Next milestones

1. Add signed local adapter registration and a long-poll/SSE decision stream.
2. Ship Codex and Claude Code adapter scripts that use their documented interaction models.
3. Persist pending requests across service restarts.
4. Add Windows/Linux driver implementations behind the same protocol.
5. Experiment separately with bristles/feet and asymmetric rumble for controller movement.
