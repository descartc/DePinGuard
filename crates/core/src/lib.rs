// Copyright (c) 2026 DescartC
//! DePinGuard Core Library
//!
//! Shared data models and cryptographic primitives used by both
//! `depinguard-agent` (signing heartbeats) and `depinguard-verifier`
//! (verifying payload integrity and node authenticity via SHA-256 + Ed25519).

use anyhow::{anyhow, Result};
use ed25519_dalek::{Signature, Signer, SigningKey, Verifier, VerifyingKey};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

/// Health status of a single monitored target on a node.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct TargetStatus {
    /// Target category: `"process"` for OS processes or `"docker"` for containers.
    pub kind: String,
    /// Configured name of the process or Docker container.
    pub name: String,
    /// Whether the target was running when the snapshot was collected.
    pub running: bool,
}

/// Unsigned telemetry snapshot emitted periodically by `depinguard-agent`.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct HeartbeatPayload {
    /// Human-readable identifier configured for this node.
    pub node_id: String,
    /// UTC timestamp in RFC 3339 format when the metrics were captured.
    pub timestamp_utc: String,
    /// Global CPU utilization percentage (0.0 - 100.0).
    pub cpu_usage_pct: f32,
    /// Currently used RAM in megabytes.
    pub ram_used_mb: u64,
    /// Total installed RAM in megabytes.
    pub ram_total_mb: u64,
    /// RAM utilization percentage (0.0 - 100.0).
    pub ram_usage_pct: f32,
    /// Aggregate used disk space across mounted volumes in gigabytes.
    pub disk_used_gb: u64,
    /// Aggregate total disk capacity across mounted volumes in gigabytes.
    pub disk_total_gb: u64,
    /// Host operating system uptime in seconds.
    pub uptime_secs: u64,
    /// Status list of all watched processes and Docker containers.
    #[serde(default)]
    pub watched_targets: Vec<TargetStatus>,
}

/// Tamper-evident heartbeat envelope transmitted from agent to verifier.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SignedHeartbeat {
    /// The underlying telemetry payload.
    pub payload: HeartbeatPayload,
    /// Hex-encoded SHA-256 digest of the canonical JSON-serialized `payload`.
    pub payload_sha256: String,
    /// Hex-encoded 32-byte Ed25519 public key identifying the sending node.
    pub pubkey_hex: String,
    /// Hex-encoded 64-byte Ed25519 signature over the raw SHA-256 digest bytes.
    pub signature_hex: String,
}

/// Serializes `payload` to JSON, hashes it with SHA-256, and signs the digest
/// using the node's Ed25519 `signing_key`.
///
/// Returns a [`SignedHeartbeat`] envelope ready to be sent over HTTP.
pub fn sign_payload(payload: HeartbeatPayload, signing_key: &SigningKey) -> Result<SignedHeartbeat> {
    let serialized = serde_json::to_vec(&payload)?;
    let hash = Sha256::digest(&serialized);
    let signature = signing_key.sign(&hash);

    Ok(SignedHeartbeat {
        payload,
        payload_sha256: hex::encode(hash),
        pubkey_hex: hex::encode(signing_key.verifying_key().to_bytes()),
        signature_hex: hex::encode(signature.to_bytes()),
    })
}

/// Verifies both the SHA-256 integrity hash and the Ed25519 signature of a
/// received [`SignedHeartbeat`].
///
/// Returns `Ok(true)` if the payload is untampered and the signature is valid,
/// `Ok(false)` if the hash or signature check fails, or `Err(...)` if the key
/// or signature fields are malformed.
pub fn verify_heartbeat(signed: &SignedHeartbeat) -> Result<bool> {
    // Recompute the SHA-256 digest over the received payload and reject any mismatch.
    let serialized = serde_json::to_vec(&signed.payload)?;
    let expected_hash = Sha256::digest(&serialized);
    if hex::encode(expected_hash) != signed.payload_sha256 {
        return Ok(false);
    }

    // Decode fixed-size Ed25519 public key (32 bytes) and signature (64 bytes).
    let pubkey_bytes: [u8; 32] = hex::decode(&signed.pubkey_hex)?
        .try_into()
        .map_err(|_| anyhow!("Invalid public key length"))?;
    let sig_bytes: [u8; 64] = hex::decode(&signed.signature_hex)?
        .try_into()
        .map_err(|_| anyhow!("Invalid signature length"))?;

    let verifying_key = VerifyingKey::from_bytes(&pubkey_bytes)?;
    let signature = Signature::from_bytes(&sig_bytes);

    Ok(verifying_key.verify(&expected_hash, &signature).is_ok())
}