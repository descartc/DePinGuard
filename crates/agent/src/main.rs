// Copyright (c) 2026 DescartC
//! DePinGuard Verifier
//!
//! Central HTTP server that receives cryptographically signed heartbeats from
//! `depinguard-agent` instances, validates their SHA-256 digests and Ed25519
//! signatures via `depinguard-core`, and exposes:
//! - `/`           : Live auto-refreshing dashboard (`static/panel.html`)
//! - `/styles.css` : Dashboard stylesheet (`static/styles.css`)
//! - `/panel.js`   : Dashboard polling and chart renderer (`static/panel.js`)
//! - `/heartbeat`  : `POST` endpoint accepting [`SignedHeartbeat`] JSON payloads
//! - `/status`     : `GET` JSON summary of all nodes and verification counters
//! - `/metrics`    : `GET` Prometheus-compatible plain-text metrics endpoint

use anyhow::Result;
use axum::{
    extract::State,
    http::{header, StatusCode},
    response::{Html, IntoResponse, Json},
    routing::{get, post},
    Router,
};
use chrono::{DateTime, Utc};
use depinguard_core::{verify_heartbeat, SignedHeartbeat, TargetStatus};
use serde::Serialize;
use std::collections::HashMap;
use std::net::SocketAddr;
use std::sync::Arc;
use tokio::sync::RwLock;

/// Embedded dashboard assets compiled directly into the verifier binary.
const DASHBOARD_HTML: &str = include_str!("../static/panel.html");
const DASHBOARD_CSS: &str = include_str!("../static/styles.css");
const DASHBOARD_JS: &str = include_str!("../static/panel.js");

/// Public API representation of a node returned by `/status` and rendered on the dashboard.
#[derive(Debug, Clone, Serialize)]
struct NodeRecord {
    node_id: String,
    pubkey_hex: String,
    last_seen_utc: String,
    seconds_since_last: i64,
    online: bool,
    verified_heartbeats: u64,
    cpu_usage_pct: f32,
    ram_used_mb: u64,
    ram_total_mb: u64,
    ram_usage_pct: f32,
    disk_used_gb: u64,
    disk_total_gb: u64,
    uptime_secs: u64,
    watched_targets: Vec<TargetStatus>,
    last_signature_prefix: String,
}

/// Internal in-memory record for a single monitored node.
#[derive(Clone)]
struct StoredNode {
    last_heartbeat: SignedHeartbeat,
    last_seen: DateTime<Utc>,
    verified_count: u64,
}

/// Shared thread-safe application state across Axum request handlers.
#[derive(Default)]
struct AppState {
    nodes: RwLock<HashMap<String, StoredNode>>,
    rejected_count: RwLock<u64>,
}

/// Threshold in seconds after which a node without a new heartbeat is marked `OFFLINE`.
const OFFLINE_TIMEOUT_SECS: i64 = 90;

/// Handles `POST /heartbeat`.
async fn handle_heartbeat(
    State(state): State<Arc<AppState>>,
    Json(signed): Json<SignedHeartbeat>,
) -> impl IntoResponse {
    match verify_heartbeat(&signed) {
        Ok(true) => {
            let node_id = signed.payload.node_id.clone();
            let mut nodes = state.nodes.write().await;
            let entry = nodes.entry(node_id.clone()).or_insert(StoredNode {
                last_heartbeat: signed.clone(),
                last_seen: Utc::now(),
                verified_count: 0,
            });
            entry.last_heartbeat = signed;
            entry.last_seen = Utc::now();
            entry.verified_count += 1;

            (
                StatusCode::OK,
                Json(serde_json::json!({
                    "status": "verified",
                    "node_id": node_id,
                    "verified_heartbeats": entry.verified_count
                })),
            )
        }
        _ => {
            let mut rejected = state.rejected_count.write().await;
            *rejected += 1;
            (
                StatusCode::UNAUTHORIZED,
                Json(serde_json::json!({
                    "status": "rejected",
                    "reason": "invalid SHA-256 digest or Ed25519 signature"
                })),
            )
        }
    }
}

/// Builds a sorted snapshot of all known nodes with computed online/offline status.
async fn build_status_list(state: &Arc<AppState>) -> Vec<NodeRecord> {
    let now = Utc::now();
    let nodes = state.nodes.read().await;
    let mut list: Vec<NodeRecord> = nodes
        .values()
        .map(|s| {
            let elapsed = (now - s.last_seen).num_seconds().max(0);
            let p = &s.last_heartbeat.payload;
            let sig = &s.last_heartbeat.signature_hex;
            NodeRecord {
                node_id: p.node_id.clone(),
                pubkey_hex: s.last_heartbeat.pubkey_hex.clone(),
                last_seen_utc: s.last_seen.to_rfc3339(),
                seconds_since_last: elapsed,
                online: elapsed <= OFFLINE_TIMEOUT_SECS,
                verified_heartbeats: s.verified_count,
                cpu_usage_pct: p.cpu_usage_pct,
                ram_used_mb: p.ram_used_mb,
                ram_total_mb: p.ram_total_mb,
                ram_usage_pct: p.ram_usage_pct,
                disk_used_gb: p.disk_used_gb,
                disk_total_gb: p.disk_total_gb,
                uptime_secs: p.uptime_secs,
                watched_targets: p.watched_targets.clone(),
                last_signature_prefix: sig.chars().take(16).collect(),
            }
        })
        .collect();
    list.sort_by(|a, b| a.node_id.cmp(&b.node_id));
    list
}

/// Handles `GET /status`, returning a JSON overview of all nodes and verification totals.
async fn handle_status(State(state): State<Arc<AppState>>) -> impl IntoResponse {
    let nodes = build_status_list(&state).await;
    let rejected = *state.rejected_count.read().await;
    let online_count = nodes.iter().filter(|n| n.online).count();

    Json(serde_json::json!({
        "service": "depinguard-verifier",
        "version": "0.1.0",
        "total_nodes": nodes.len(),
        "online_nodes": online_count,
        "rejected_heartbeats": rejected,
        "nodes": nodes
    }))
}

/// Handles `GET /metrics`, exposing node and target telemetry in Prometheus format.
async fn handle_metrics(State(state): State<Arc<AppState>>) -> impl IntoResponse {
    let nodes = build_status_list(&state).await;
    let rejected = *state.rejected_count.read().await;
    let mut out = String::new();
    out.push_str("# HELP depinguard_rejected_heartbeats_total Total rejected invalid heartbeats\n");
    out.push_str("# TYPE depinguard_rejected_heartbeats_total counter\n");
    out.push_str(&format!("depinguard_rejected_heartbeats_total {}\n", rejected));

    for n in nodes {
        let up = if n.online { 1 } else { 0 };
        out.push_str(&format!(
            "depinguard_node_online{{node_id=\"{}\"}} {}\n",
            n.node_id, up
        ));
        out.push_str(&format!(
            "depinguard_node_cpu_percent{{node_id=\"{}\"}} {:.1}\n",
            n.node_id, n.cpu_usage_pct
        ));
        out.push_str(&format!(
            "depinguard_node_ram_percent{{node_id=\"{}\"}} {:.1}\n",
            n.node_id, n.ram_usage_pct
        ));
        out.push_str(&format!(
            "depinguard_node_verified_heartbeats_total{{node_id=\"{}\"}} {}\n",
            n.node_id, n.verified_heartbeats
        ));

        for t in &n.watched_targets {
            let t_up = if t.running { 1 } else { 0 };
            out.push_str(&format!(
                "depinguard_target_up{{node_id=\"{}\",kind=\"{}\",name=\"{}\"}} {}\n",
                n.node_id, t.kind, t.name, t_up
            ));
        }
    }

    (
        StatusCode::OK,
        [(header::CONTENT_TYPE, "text/plain; version=0.0.4")],
        out,
    )
}

/// Serves `static/panel.html`.
async fn handle_dashboard() -> Html<&'static str> {
    Html(DASHBOARD_HTML)
}

/// Serves `static/styles.css`.
async fn handle_styles() -> impl IntoResponse {
    (
        StatusCode::OK,
        [(header::CONTENT_TYPE, "text/css; charset=utf-8")],
        DASHBOARD_CSS,
    )
}

/// Serves `static/panel.js`.
async fn handle_script() -> impl IntoResponse {
    (
        StatusCode::OK,
        [(header::CONTENT_TYPE, "application/javascript; charset=utf-8")],
        DASHBOARD_JS,
    )
}

#[tokio::main]
async fn main() -> Result<()> {
    let state = Arc::new(AppState::default());

    let app = Router::new()
        .route("/", get(handle_dashboard))
        .route("/styles.css", get(handle_styles))
        .route("/panel.js", get(handle_script))
        .route("/heartbeat", post(handle_heartbeat))
        .route("/status", get(handle_status))
        .route("/metrics", get(handle_metrics))
        .with_state(state);

    let addr: SocketAddr = "0.0.0.0:8085".parse()?;
    println!("DePinGuard Verifier v0.1.0 listening on http://{}", addr);
    println!("Dashboard : http://127.0.0.1:8085/");
    println!("Status    : http://127.0.0.1:8085/status");
    println!("Metrics   : http://127.0.0.1:8085/metrics");

    let listener = tokio::net::TcpListener::bind(addr).await?;
    axum::serve(listener, app).await?;
    Ok(())
}