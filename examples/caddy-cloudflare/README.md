# Public HTTPS Front Door: Cloudflare Tunnel + Caddy

This configuration puts a Sail control plane behind public HTTPS with **zero open inbound ports**
on the host firewall, serving the entire Sail wire protocol (REST API, unbuffered SSE `/v1/stream`,
passkey ceremonies, `/.well-known/apple-app-site-association`, outbound runner tunnels
`/v1/runner/connect`, and binary `SAILPT10` terminal/files WebSockets `/v1/terminal/ws`).

## Domain Layout (Multi-Company Ready)

- **Shared Passkey RP ID:** `sail.standardapplied.com`
  - Serves `GET /.well-known/apple-app-site-association` (`200`, `application/json`, no redirect).
- **Per-Company Control Plane:** `<company>.sail.standardapplied.com` (for example `sa.sail.standardapplied.com`).
  - WebAuthn natively accepts any subdomain of `rp_id` (`sail.standardapplied.com`), so every
    company runs its own isolated Sail server and SQLite database while sharing one Apple Associated
    Domains entitlement (`webcredentials:sail.standardapplied.com`).

## Host Configuration

```bash
# Bind Sail strictly to loopback (zero public TCP exposure).
sudo sail host config set webauthn-rp-id sail.standardapplied.com
sudo sail host config set webauthn-rp-name "Sail"
sudo sail host config set webauthn-origin https://sa.sail.standardapplied.com
sudo sail host config set trusted-proxies 127.0.0.1/8,::1/128
sudo sail host config set terminal-listen 127.0.0.1:7444
sudo sail host config set api-listen none

# Start Sail (in systemd unit sail-api.service):
sail server start \
  --host 127.0.0.1 \
  --port 7070 \
  --runner-port 7071 \
  --portal-port 7072
```

## Verification Checklist

```bash
curl -fsS https://sa.sail.standardapplied.com/v1/health
# -> {"schema_version":1,"status":"ok"}

curl -fsSI https://sa.sail.standardapplied.com/.well-known/apple-app-site-association
# -> HTTP/2 200, content-type: application/json (no 301/302 redirect)

curl -fsSI https://sail.standardapplied.com/.well-known/apple-app-site-association
# -> HTTP/2 200, content-type: application/json (no 301/302 redirect)
```

## Notes

- **Cloudflare Idle Timeout (100 s):** `StreamHandler` emits SSE keepalives and `RunnerTunnelDoor`
  emits RFC 6455 WebSocket `PING` frames every 15 s on both `/v1/runner/connect` and
  `/v1/terminal/ws`, keeping idle streams and terminals alive indefinitely.
- **Rate Limits:** With `trusted-proxies` set to `127.0.0.1/8,::1/128`, Sail resolves the real
  client IP from `X-Forwarded-For` (right-to-left) / `CF-Connecting-IP` and enforces per-IP limits
  with `HTTP 429` + `Retry-After` on `/v1/auth/*`, `/login`, `/enroll`, OAuth callbacks,
  `/v1/runner/connect`, `/v1/terminal/ws`, `/v1/health`, and `/.well-known/apple-app-site-association`.
- **Private / Tailscale Self-Hosting:** Leaving `trusted-proxies` unset and binding a private
  address keeps direct plain-HTTP + raw-TCP terminal behavior unchanged.
