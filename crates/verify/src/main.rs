// Copyright (c) 2026 DescartC
//! DePinGuard Standalone Cryptographic Verifier CLI
//!
//! Validates a [`SignedHeartbeat`] JSON payload offline using `depinguard-core`
//! (SHA-256 digest + Ed25519 signature verification).
//!
//! Usage:
//!   depinguard-verify heartbeat.json
//!   cat heartbeat.json | depinguard-verify

use depinguard_core::{verify_heartbeat, SignedHeartbeat};
use std::env;
use std::fs;
use std::io::{self, Read};
use std::process;

fn main() {
    let args: Vec<String> = env::args().collect();

    let json_input = if args.len() > 1 {
        let path = &args[1];
        match fs::read_to_string(path) {
            Ok(content) => content,
            Err(err) => {
                eprintln!("ERROR: Failed to read '{}': {}", path, err);
                process::exit(2);
            }
        }
    } else {
        let mut buf = String::new();
        if let Err(err) = io::stdin().read_to_string(&mut buf) {
            eprintln!("ERROR: Failed to read stdin: {}", err);
            process::exit(2);
        }
        buf
    };

    if json_input.trim().is_empty() {
        eprintln!("Usage: depinguard-verify <heartbeat.json>");
        eprintln!("   or: cat heartbeat.json | depinguard-verify");
        process::exit(2);
    }

    let signed: SignedHeartbeat = match serde_json::from_str(&json_input) {
        Ok(s) => s,
        Err(err) => {
            eprintln!("INVALID: Failed to parse SignedHeartbeat JSON: {}", err);
            process::exit(1);
        }
    };

    match verify_heartbeat(&signed) {
        Ok(true) => {
            println!("VALID");
            println!("  node_id   : {}", signed.payload.node_id);
            println!("  pubkey    : {}", signed.pubkey_hex);
            println!("  signature : {}", signed.signature_hex);
            process::exit(0);
        }
        Ok(false) => {
            eprintln!("INVALID: SHA-256 digest or Ed25519 signature mismatch.");
            process::exit(1);
        }
        Err(err) => {
            eprintln!("INVALID: Verification error: {}", err);
            process::exit(1);
        }
    }
}
