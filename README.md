# xblox

`xblox` turns a connected Xbox controller into a local, agent-neutral physical approval device. It is a headless macOS service: agents publish events over HTTP, the service plays distinct haptic patterns, and controller button presses become durable approval decisions.

## Status

This repository contains the first MVP. It provides a localhost-only HTTP server, an in-memory event/decision store, Xbox controller discovery, A/B approval controls, and best-effort haptics via Apple's GameController framework.

## Run

Requirements: macOS 13+, Xcode command-line tools, and an Xbox controller paired to the Mac.

```bash
swift run xblox
```

The service listens on `http://127.0.0.1:8765`.

## Agent protocol

Create an approval request:

```bash
curl -X POST http://127.0.0.1:8765/v1/events \
  -H 'content-type: application/json' \
  -d '{"source":"codex","type":"approval_required","id":"deploy-api","message":"Deploy API to production?","priority":"high"}'
```

When the controller is connected, `A` approves the most recent pending request and `B` rejects it. An adapter can poll for the decision:

```bash
curl http://127.0.0.1:8765/v1/decisions/deploy-api
```

Other event types are `agent_started`, `agent_completed`, and `agent_failed`.

## API

| Method | Path | Purpose |
| --- | --- | --- |
| `GET` | `/health` | Service and controller status |
| `POST` | `/v1/events` | Publish an agent event |
| `GET` | `/v1/events` | Read the local event history |
| `GET` | `/v1/decisions/:id` | Read one approval decision |
| `POST` | `/v1/decisions` | Record a decision from a local adapter |

`xblox` deliberately does not call Codex, Claude, or a browser itself. Each agent receives a tiny adapter that publishes events and acts on a returned decision in its own supported integration surface.

See [PRD.md](PRD.md) for the product definition and delivery plan.
