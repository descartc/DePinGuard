#!/usr/bin/env bash
# Copyright (c) 2026 DescartC
#
# DePinGuard Agent Installer (Linux / systemd)
#
# Installs the `depinguard-agent` binary to /opt/depinguard (building it from
# source with Cargo if missing), creates or updates `config.toml` with the
# target verifier endpoint, installs the `/usr/local/bin/depinguard-set-endpoint`
# helper CLI, and registers/restarts the persistent systemd service.

set -euo pipefail

# Installation paths and systemd service metadata.
INSTALL_DIR="/opt/depinguard"
SERVICE_NAME="depinguard-agent"
SERVICE_FILE="/etc/systemd/system/${SERVICE_NAME}.service"
HELPER_BIN="/usr/local/bin/depinguard-set-endpoint"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
BIN_SRC="${PROJECT_ROOT}/target/release/depinguard-agent"
CONFIG_FILE="${INSTALL_DIR}/config.toml"

# Ensure the script is executed with root privileges.
if [[ "${EUID}" -ne 0 ]]; then
  echo "[ERROR] Please run as root: sudo ./deploy/install.sh [VERIFIER_URL]"
  exit 1
fi

# 1. Read the verifier endpoint from the first CLI argument, or prompt interactively.
ENDPOINT_INPUT="${1:-}"
if [[ -z "${ENDPOINT_INPUT}" ]]; then
  if [[ -t 0 ]]; then
    read -r -p "Verifier IP/URL [http://127.0.0.1:8085/heartbeat]: " ENDPOINT_INPUT
  fi
fi

# Normalizes a raw IP:PORT or URL input into a valid `/heartbeat` endpoint URL.
normalize_endpoint() {
  local val="${1:-}"
  if [[ -z "${val}" ]]; then
    echo "http://127.0.0.1:8085/heartbeat"
    return
  fi
  if [[ "${val}" != http://* && "${val}" != https://* ]]; then
    val="http://${val}"
  fi
  if [[ "${val}" != */heartbeat ]]; then
    val="${val%/}/heartbeat"
  fi
  echo "${val}"
}

ENDPOINT="$(normalize_endpoint "${ENDPOINT_INPUT}")"

# 2. Verify the release binary exists, or build it from source if Cargo is available.
echo "[1/5] Preparing binary..."
if [[ ! -f "${BIN_SRC}" ]]; then
  if command -v cargo >/dev/null 2>&1; then
    echo "Release binary not found. Building depinguard-agent..."
    (cd "${PROJECT_ROOT}" && cargo build --release -p depinguard-agent)
  else
    echo "[ERROR] Neither ${BIN_SRC} nor cargo was found."
    exit 1
  fi
fi

# 3. Install the agent binary and create/update the configuration file.
echo "[2/5] Installing to ${INSTALL_DIR}..."
mkdir -p "${INSTALL_DIR}"
install -m 755 "${BIN_SRC}" "${INSTALL_DIR}/depinguard-agent"

if [[ ! -f "${CONFIG_FILE}" ]]; then
  cat > "${CONFIG_FILE}" <<EOF
node_id = "depin-node-01"
interval_secs = 30
cpu_alert_threshold = 90.0
ram_alert_threshold = 90.0
webhook_url = ""
heartbeat_endpoint = "${ENDPOINT}"
watch_processes = []
watch_docker_containers = []
EOF
  echo "Created ${CONFIG_FILE} with endpoint: ${ENDPOINT}"
else
  # Only overwrite the existing endpoint when the user explicitly provided a new value.
  if [[ -n "${ENDPOINT_INPUT}" ]]; then
    if grep -q '^heartbeat_endpoint' "${CONFIG_FILE}"; then
      sed -i "s|^heartbeat_endpoint = .*|heartbeat_endpoint = \"${ENDPOINT}\"|" "${CONFIG_FILE}"
    else
      echo "heartbeat_endpoint = \"${ENDPOINT}\"" >> "${CONFIG_FILE}"
    fi
    echo "Updated heartbeat_endpoint in ${CONFIG_FILE} -> ${ENDPOINT}"
  else
    echo "Existing ${CONFIG_FILE} preserved."
  fi
fi

# 4. Install the global helper CLI for updating the verifier endpoint after setup.
echo "[3/5] Installing depinguard-set-endpoint helper..."
cat > "${HELPER_BIN}" <<'EOF'
#!/usr/bin/env bash
# Copyright (c) 2026 DescartC
#
# Updates `heartbeat_endpoint` in /opt/depinguard/config.toml and restarts
# the `depinguard-agent` systemd service so the new endpoint takes effect.
set -euo pipefail

CONFIG_FILE="/opt/depinguard/config.toml"
SERVICE_NAME="depinguard-agent"

if [[ "${EUID}" -ne 0 ]]; then
  echo "[ERROR] Please run as root: sudo depinguard-set-endpoint <IP_OR_URL>"
  exit 1
fi

INPUT="${1:-}"
if [[ -z "${INPUT}" ]]; then
  echo "Usage: sudo depinguard-set-endpoint <IP:PORT or FULL_URL>"
  echo "Example: sudo depinguard-set-endpoint 192.168.1.50:8085"
  exit 1
fi

# Prepend http:// and append /heartbeat if omitted.
if [[ "${INPUT}" != http://* && "${INPUT}" != https://* ]]; then
  INPUT="http://${INPUT}"
fi
if [[ "${INPUT}" != */heartbeat ]]; then
  INPUT="${INPUT%/}/heartbeat"
fi

# Replace the existing endpoint line or append it if missing.
if grep -q '^heartbeat_endpoint' "${CONFIG_FILE}"; then
  sed -i "s|^heartbeat_endpoint = .*|heartbeat_endpoint = \"${INPUT}\"|" "${CONFIG_FILE}"
else
  echo "heartbeat_endpoint = \"${INPUT}\"" >> "${CONFIG_FILE}"
fi

systemctl restart "${SERVICE_NAME}"
echo "Updated endpoint -> ${INPUT}"
echo "Restarted ${SERVICE_NAME} successfully."
EOF
chmod 755 "${HELPER_BIN}"

# 5. Install the systemd unit file (using the bundled unit file if present).
echo "[4/5] Installing systemd service..."
if [[ -f "${SCRIPT_DIR}/depinguard-agent.service" ]]; then
  install -m 644 "${SCRIPT_DIR}/depinguard-agent.service" "${SERVICE_FILE}"
else
  # Generate a default systemd unit file when running outside the full repository layout.
  cat > "${SERVICE_FILE}" <<EOF
[Unit]
Description=DePinGuard Node Health Agent
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
WorkingDirectory=${INSTALL_DIR}
ExecStart=${INSTALL_DIR}/depinguard-agent
Restart=always
RestartSec=5
StandardOutput=journal
StandardError=journal
User=root

[Install]
WantedBy=multi-user.target
EOF
fi

# 6. Reload systemd, enable autostart on boot, and start/restart the agent service.
echo "[5/5] Enabling and restarting ${SERVICE_NAME}..."
systemctl daemon-reload
systemctl enable "${SERVICE_NAME}"
systemctl restart "${SERVICE_NAME}"

echo ""
echo "DePinGuard Agent installed and running!"
echo "  Config   : ${CONFIG_FILE}"
echo "  Endpoint : ${ENDPOINT}"
echo "  Change IP: sudo depinguard-set-endpoint <IP:PORT>"
echo "  Status   : sudo systemctl status ${SERVICE_NAME}"
echo "  Logs     : sudo journalctl -u ${SERVICE_NAME} -f"