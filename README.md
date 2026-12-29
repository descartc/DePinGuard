# DePinGuard

**Cryptographically verified telemetry and uptime monitoring stack for Decentralized Physical Infrastructure Networks (DePIN).**

DePinGuard eliminates blind trust in node status reporting by requiring every heartbeat from a monitored node to be **SHA-256 hashed and signed with Ed25519** before it is accepted, indexed, or displayed. Built in Rust for low overhead, high reliability, and straightforward deployment across Linux, Windows, and Docker.

---

## Architecture

DePinGuard is structured as a modular Rust workspace with four crates:

* **`depinguard-core` (`crates/core`):** Shared data structures (`SignedHeartbeat`, `TargetStatus`), SHA-256 payload hashing, and Ed25519 signing/verification logic.
* **`depinguard-agent` (`crates/agent`):** Lightweight node agent that collects CPU, RAM, disk, uptime, and watched process/Docker container states, signs each payload using the local private key (`node.key`), and posts it to the verifier.
* **`depinguard-verifier` (`crates/verifier`):** Axum-based HTTP ingestion server that verifies signatures, exposes `/status` (JSON) and `/metrics` (Prometheus), and serves an embedded real-time dashboard via `include_str!`.
* **`depinguard-verify` (`crates/verify`):** Standalone offline CLI tool that validates `SignedHeartbeat` JSON payloads independently of any running verifier server.

---

## Data Flow

1. **Collect:** `depinguard-agent` reads system metrics (CPU, RAM, disk, uptime) and watched targets every 30 seconds.
2. **Sign:** The payload is hashed with SHA-256 and signed using the node's Ed25519 private key (`node.key`), producing a 128-character hexadecimal signature.
3. **Transmit:** The agent sends `POST /heartbeat` containing `{ payload, pubkey_hex, signature_hex }`.
4. **Verify:** `depinguard-verifier` recomputes the SHA-256 digest and validates the Ed25519 signature.
   * **Valid:** Updates the node registry and displays the node as `ONLINE` on the dashboard.
   * **Invalid / Tampered:** Immediately rejects the request with `401 Unauthorized` and increments `rejected_heartbeats`.

---

## Security Guarantees

* **Authentication:** Only a machine holding the matching private key (`node.key`) can generate a valid signature for its `pubkey_hex`.
* **Integrity:** Modifying any telemetry field (CPU, RAM, disk, uptime, or target status) invalidates the signature and triggers rejection.
* **Non-Repudiation:** Signed heartbeats can be exported and audited offline using `depinguard-verify` or any standard Ed25519 implementation.

---

## Quick Start

### Verifier via Docker (Recommended)
```bash
docker compose up -d --build
docker ps --filter "name=depinguard-verifier"
curl -s http://127.0.0.1:8085/status
```
Dashboard URL: `http://127.0.0.1:8085/`

### Verifier via Cargo
```bash
cargo run --release -p depinguard-verifier
```

### Agent Configuration (`config.toml`)
```toml
heartbeat_endpoint = "http://127.0.0.1:8085/heartbeat"
# Optional: monitor specific Docker containers
watch_docker_containers = ["depinguard-verifier"]
```

*(On Windows, the scheduled task `DePinGuardAgent` reads from `C:\ProgramData\DePinGuard\config.toml`. Restart it after changes with `Restart-ScheduledTask -TaskName "DePinGuardAgent"`.)*

---

## Offline Signature Verification

Build and run the standalone CLI verifier against any saved `SignedHeartbeat` JSON payload:

```bash
cargo build --release -p depinguard-verify

# From a file
./target/release/depinguard-verify heartbeat.json

# Or via stdin
cat heartbeat.json | ./target/release/depinguard-verify
```

**Exit Codes:** `0` (`VALID`), `1` (`INVALID` / mismatch), `2` (usage or I/O error).

---

## API Endpoints

| Endpoint | Method | Description |
| --- | --- | --- |
| `/` | `GET` | Real-time dashboard with full 128-character Ed25519 signature display. |
| `/status` | `GET` | JSON summary of registered nodes, online states, and rejected count. |
| `/metrics` | `GET` | Prometheus-compatible metrics endpoint. |
| `/heartbeat` | `POST` | Ingests and cryptographically verifies signed agent heartbeats. |

---

## Building from Source

```bash
cargo build --release --workspace
```

---

## Roadmap

* [x] Core SHA-256 + Ed25519 verification engine (`depinguard-core`)
* [x] Node telemetry agent (`depinguard-agent`)
* [x] Axum verifier with embedded dashboard & Prometheus `/metrics`
* [x] Full 128-character Ed25519 signature display
* [x] Docker & Docker Compose deployment
* [x] Standalone offline CLI verifier (`depinguard-verify`)
* [ ] Browser-based standalone verifier (`verify.html`)
* [ ] On-chain attestation bridge (Solana / EVM proof anchoring)

## Updating the Verifier IP / Endpoint

If your verifier moves to a different machine, WSL2 instance, or LAN IP address, update `heartbeat_endpoint` in the agent's `config.toml` and restart the agent.

* **Local / WSL2 Docker (same machine):** `[http://127.0.0.1:8085/heartbeat](http://127.0.0.1:8085/heartbeat)`
* **LAN / Another machine:** `http://<VERIFIER_IP>:8085/heartbeat` (e.g., `[http://192.168.1.104:8085/heartbeat](http://192.168.1.104:8085/heartbeat)`)

### Windows (PowerShell as Administrator)
```powershell
(Get-Content "C:\ProgramData\DePinGuard\config.toml" -Raw).Replace("192.168.1.104:8085", "127.0.0.1:8085") | Set-Content "C:\ProgramData\DePinGuard\config.toml" -Encoding UTF8 -NoNewline
Restart-ScheduledTask -TaskName "DePinGuardAgent"
```

### Linux
```bash
sudo sed -i "s|<OLD_IP>:8085|<NEW_IP>:8085|g" /etc/depinguard/config.toml
sudo systemctl restart depinguard-agent
```

### Verify
```bash
curl -s http://<NEW_IP>:8085/status
```

---

## License

[MIT License](LICENSE)

## Copyright

Copyright (c) 2026 DescartC.
---