#!/usr/bin/env bash
# Copyright (c) 2026 DescartC
#
# DePinGuard Verifier Installer (Linux / systemd)
#
# Installs the `depinguard-verifier` binary to /opt/depinguard (building it
# from source with Cargo if missing) and registers/restarts it as a persistent
# systemd service listening on port 8085.

set -euo pipefail

# Installation paths and systemd service metadata.
INSTALL_DIR="/opt/depinguard"
SERVICE_NAME="depinguard-verifier"
SERVICE_FILE="/etc/systemd/system/${SERVICE_NAME}.service"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
BIN_SRC="${PROJECT_ROOT}/target/release/depinguard-verifier"

# Ensure the script is executed with root privileges.
if [[ "${EUID}" -ne 0 ]]; then
  echo "[ERROR] Please run as root: sudo ./deploy/install-verifier.sh"
  exit 1
fi

# 1. Verify the release binary exists, or build it from source if Cargo is available.
echo "[1/3] Preparing binary..."
if [[ ! -f "${BIN_SRC}" ]]; then
  if command -v cargo >/dev/null 2>&1; then
    echo "Release binary not found. Building depinguard-verifier..."
    (cd "${PROJECT_ROOT}" && cargo build --release -p depinguard-verifier)
  else
    echo "[ERROR] Neither ${BIN_SRC} nor cargo was found."
    exit 1
  fi
fi

# 2. Install the binary and systemd unit file (using the bundled unit file if present).
echo "[2/3] Installing to ${INSTALL_DIR}..."
mkdir -p "${INSTALL_DIR}"
install -m 755 "${BIN_SRC}" "${INSTALL_DIR}/depinguard-verifier"

if [[ -f "${SCRIPT_DIR}/depinguard-verifier.service" ]]; then
  install -m 644 "${SCRIPT_DIR}/depinguard-verifier.service" "${SERVICE_FILE}"
else
  # Generate a default systemd unit file when running outside the full repository layout.
  cat > "${SERVICE_FILE}" <<EOF
[Unit]
Description=DePinGuard Verifier API and Live Dashboard
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
WorkingDirectory=${INSTALL_DIR}
ExecStart=${INSTALL_DIR}/depinguard-verifier
Restart=always
RestartSec=5
StandardOutput=journal
StandardError=journal
User=root

[Install]
WantedBy=multi-user.target
EOF
fi

# 3. Reload systemd, enable autostart on boot, and start/restart the verifier service.
echo "[3/3] Enabling and restarting ${SERVICE_NAME}..."
systemctl daemon-reload
systemctl enable "${SERVICE_NAME}"
systemctl restart "${SERVICE_NAME}"

echo ""
echo "DePinGuard Verifier installed and running!"
echo "  Dashboard: http://127.0.0.1:8085/"
echo "  Status   : sudo systemctl status ${SERVICE_NAME}"
echo "  Logs     : sudo journalctl -u ${SERVICE_NAME} -f"
echo "  Firewall : sudo ufw allow 8085/tcp (if running on a remote VPS)"