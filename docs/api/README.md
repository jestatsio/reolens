# Reolens Local API

A clean, versioned, **Reolink-agnostic** REST API for the cameras Reolens
manages. It is the single contract the app's own surfaces and external
consumers (Home Assistant, scripts, third-party apps) are both built on.

- **Contract source of truth:** the `ReolensCore` Swift target
  (`Sources/ReolensCore/`). The resource types here mirror those DTOs exactly —
  if they ever disagree, `ReolensCore` wins, and that's a bug to fix here.
- **Formal schema:** [`openapi.yaml`](openapi.yaml) (OpenAPI 3.1). The running
  server also serves it at `GET /v1/openapi.json`.

## Design principles

1. **Reolink quirks never leak.** Trigger bitfields, session caps, and
   firmware-shaped fields are mapped to clean resources before they reach a
   consumer. Detection categories use a normalized vocabulary (`person`,
   `pet`) — not Reolink's `people` / `dog_cat`.
2. **Privacy-first, LAN-local.** The server is **inbound, never beyond your
   LAN, opt-in, and off by default** — the user's own device, no cloud (AGENTS.md §5, same
   spirit as the Hub). Credentials never appear in responses by default.
3. **Stable & versioned.** All routes live under `/v1`. Changes within `v1`
   are additive and backward-compatible (AGENTS.md §7); a breaking change mints
   `/v2`.
4. **Relay-ready.** The wire is plain JSON-over-HTTP with a bearer token, so a
   future end-to-end-encrypted relay can carry the identical contract without
   any schema change.

## Authentication

Every route except the public contract document (`GET /v1/openapi.json`)
requires a bearer token — including `GET /v1/health`, so an
unauthenticated LAN peer cannot enumerate the fleet (the resulting 401
still proves the server is up):

```
Authorization: Bearer <token>
```

Tokens are generated in the app (Settings → Local API) and stored in
the Keychain. They stay copyable there; Regenerate replaces one without
touching the other. They are compared in constant time.

| Token | Can do |
|---|---|
| Full access | Everything in this contract |
| Snapshot-only (0.10.2) | `GET` `/v1/health`, `/v1/cameras`, `/v1/cameras/{id}`, `/v1/cameras/{id}/channels`, and `…/channels/{ch}/snapshot` |
| Snapshot-only, with **Also allow recordings** on | The same, plus `GET` `…/channels/{ch}/recordings` and `…/recordings/{rid}/download` |

The snapshot-only token gets a `403 forbidden` for everything else. Its
responses leave out `host`, and a name that contains the device's address
is replaced with the model or device kind (or dropped, for a channel).
Give it to anything that only needs to look, such as an AI agent.

**This Mac only** (0.10.2) binds the API to `127.0.0.1`, so the port is
closed to the network. It is on by default, except on a Mac that was
already running the API when it updated. With it off, the API listens on
the LAN and refuses peers outside loopback / RFC-1918.

## Conventions

- **Envelope.** JSON resource endpoints return `{ "data": …, "meta": … }` on
  success and `{ "error": { "code", "message", "status" } }` on failure.
  Binary endpoints (snapshot, recording download) and the SSE event stream are exceptions — they
  emit raw bytes / bare event JSON.
- **Errors.** Branch on the stable `error.code` (e.g. `camera_not_found`), not
  on `message` text. `message` never contains credentials or URLs with auth.
- **Time.** All timestamps are ISO-8601.
- **Pagination.** Recordings use an opaque `cursor`; follow `meta.nextCursor`
  until it is absent.

## Endpoints

| Method & path | Purpose |
|---|---|
| `GET /v1/health` | Liveness + summary (auth required; a 401 still proves liveness) |
| `GET /v1/cameras` | List cameras |
| `GET /v1/cameras/{id}` | One camera |
| `GET /v1/cameras/{id}/channels` | Channels on a camera |
| `GET /v1/cameras/{id}/diagnostics` | Connection state + control transport |
| `POST /v1/cameras/{id}/reboot` | Reboot the camera |
| `GET /v1/cameras/{id}/channels/{ch}/snapshot` | Current still (`image/jpeg`) |
| `GET /v1/cameras/{id}/channels/{ch}/stream` | Stream references (mjpeg/rtsp/hls) |
| `GET /v1/cameras/{id}/channels/{ch}/mjpeg` | Live MJPEG video (multipart) |
| `POST /v1/cameras/{id}/channels/{ch}/ptz` | Pan/tilt/zoom |
| `GET /v1/cameras/{id}/channels/{ch}/recordings` | Search recordings, at most 31 days at a time |
| `GET /v1/cameras/{id}/channels/{ch}/recordings/{rid}/download` | Download a clip as MP4. Percent-encode `rid`, and list the clip with a search of the same camera first |
| `GET /v1/cameras/{id}/channels/{ch}/settings` | Read channel settings |
| `PATCH /v1/cameras/{id}/channels/{ch}/settings` | Partial settings update |
| `GET /v1/events` | Live motion/AI events (SSE) |
| `GET /v1/openapi.json` | This contract |

## Examples

```bash
TOKEN=… ; BASE=http://localhost:8443/v1

# List cameras
curl -H "Authorization: Bearer $TOKEN" "$BASE/cameras"

# Snapshot to a file
curl -H "Authorization: Bearer $TOKEN" \
  "$BASE/cameras/CAM-1/channels/0/snapshot" -o snap.jpg

# Nudge a PTZ camera left
curl -X POST -H "Authorization: Bearer $TOKEN" \
  -H "Content-Type: application/json" \
  -d '{"op":"left","speed":32}' \
  "$BASE/cameras/CAM-1/channels/0/ptz"

# Check a camera's connection diagnostics (incl. control transport)
curl -H "Authorization: Bearer $TOKEN" "$BASE/cameras/CAM-1/diagnostics"

# Reboot a camera
curl -X POST -H "Authorization: Bearer $TOKEN" "$BASE/cameras/CAM-1/reboot"

# Follow the live event stream
curl -N -H "Authorization: Bearer $TOKEN" "$BASE/events"

# Recordings for a day, person-triggered only
curl -H "Authorization: Bearer $TOKEN" \
  "$BASE/cameras/CAM-1/channels/0/recordings?from=2026-05-30T00:00:00Z&to=2026-05-30T23:59:59Z&types=person"
```

## Home Assistant

Point a `generic` camera at the MJPEG URL from `GET …/stream` (`still_image_url`
→ the snapshot endpoint, `stream_source` → the MJPEG endpoint). Both carry the
bearer token, so no Reolink credentials are exposed to Home Assistant.

## Status

Shipping since 0.9.0 (macOS, opt-in): the in-process adapter (`LiveCameraAPI`),
the HTTP facade (`ReolensServer`), and the Settings → Local API toggle.
0.10.0 adds first-party consumers of this contract — the `reolens-cli`
command-line tool and MCP server ([docs/cli-mcp.md](../cli-mcp.md)) — with no
wire changes. 0.10.2 returns recording clips as bytes. HLS streaming,
two-way audio, and the end-to-end-encrypted relay transport are later phases.
