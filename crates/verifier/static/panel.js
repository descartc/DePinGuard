// Copyright (c) 2026 DescartC
// DePinGuard Verifier Dashboard â€” Zero-dependency live polling and Canvas charts.

const MAX_SAMPLES = 30;
const REFRESH_MS = 3000;

const cpuHistory = [];
const ramHistory = [];

/**
 * Escapes dynamic strings before injecting them into HTML to prevent XSS.
 */
function escapeHtml(str) {
  return String(str).replace(/[&<>"']/g, (ch) => ({
    "&": "&amp;",
    "<": "&lt;",
    ">": "&gt;",
    '"': "&quot;",
    "'": "&#39;",
  }[ch]));
}

/**
 * Returns a semantic color based on resource utilization percentage.
 */
function usageColor(pct) {
  if (pct >= 85) return "#f87171";
  if (pct >= 65) return "#fbbf24";
  return "#34d399";
}

/**
 * Renders a smooth area line chart onto a high-DPI HTML5 canvas.
 */
function drawAreaChart(canvasId, values, strokeColor, fillTop, fillBottom) {
  const canvas = document.getElementById(canvasId);
  if (!canvas) return;

  const rect = canvas.getBoundingClientRect();
  const dpr = window.devicePixelRatio || 1;
  const width = Math.max(200, Math.floor(rect.width));
  const height = Math.max(120, Math.floor(rect.height));

  if (canvas.width !== width * dpr || canvas.height !== height * dpr) {
    canvas.width = width * dpr;
    canvas.height = height * dpr;
  }

  const ctx = canvas.getContext("2d");
  ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
  ctx.clearRect(0, 0, width, height);

  const padLeft = 36;
  const padRight = 10;
  const padTop = 10;
  const padBottom = 22;
  const plotW = width - padLeft - padRight;
  const plotH = height - padTop - padBottom;

  // Draw horizontal percentage gridlines (0%, 25%, 50%, 75%, 100%).
  ctx.font = "11px ui-monospace, SFMono-Regular, Menlo, monospace";
  ctx.textAlign = "right";
  ctx.textBaseline = "middle";
  for (let i = 0; i <= 4; i++) {
    const pct = i * 25;
    const y = padTop + plotH - (pct / 100) * plotH;
    ctx.strokeStyle = "rgba(148, 163, 184, 0.12)";
    ctx.lineWidth = 1;
    ctx.beginPath();
    ctx.moveTo(padLeft, y);
    ctx.lineTo(width - padRight, y);
    ctx.stroke();

    ctx.fillStyle = "#64748b";
    ctx.fillText(`${pct}%`, padLeft - 8, y);
  }

  if (values.length === 0) return;

  const stepX = values.length > 1 ? plotW / (MAX_SAMPLES - 1) : 0;
  const startOffset = (MAX_SAMPLES - values.length) * stepX;

  const points = values.map((val, idx) => {
    const clamped = Math.max(0, Math.min(100, val));
    return {
      x: padLeft + startOffset + idx * stepX,
      y: padTop + plotH - (clamped / 100) * plotH,
    };
  });

  // Area gradient fill under the curve.
  const grad = ctx.createLinearGradient(0, padTop, 0, padTop + plotH);
  grad.addColorStop(0, fillTop);
  grad.addColorStop(1, fillBottom);

  ctx.beginPath();
  ctx.moveTo(points[0].x, padTop + plotH);
  points.forEach((p) => ctx.lineTo(p.x, p.y));
  ctx.lineTo(points[points.length - 1].x, padTop + plotH);
  ctx.closePath();
  ctx.fillStyle = grad;
  ctx.fill();

  // Stroke main telemetry line.
  ctx.beginPath();
  points.forEach((p, idx) => {
    if (idx === 0) ctx.moveTo(p.x, p.y);
    else ctx.lineTo(p.x, p.y);
  });
  ctx.strokeStyle = strokeColor;
  ctx.lineWidth = 2.25;
  ctx.lineJoin = "round";
  ctx.lineCap = "round";
  ctx.stroke();

  // Highlight the latest sample with a glowing point.
  const last = points[points.length - 1];
  ctx.beginPath();
  ctx.arc(last.x, last.y, 4, 0, Math.PI * 2);
  ctx.fillStyle = strokeColor;
  ctx.fill();
  ctx.beginPath();
  ctx.arc(last.x, last.y, 7.5, 0, Math.PI * 2);
  ctx.fillStyle = fillTop;
  ctx.fill();
}

/**
 * Renders status badges for all watched processes and Docker containers.
 */
function renderTargets(targets) {
  if (!targets || !targets.length) {
    return '<span class="muted">&mdash;</span>';
  }
  return (
    '<div class="badges">' +
    targets
      .map((t) => {
        const cls = t.running ? "badge badge-up" : "badge badge-down";
        const state = t.running ? "UP" : "DOWN";
        return `<span class="${cls}" title="${escapeHtml(t.kind)}">${escapeHtml(t.name)}: ${state}</span>`;
      })
      .join("") +
    "</div>"
  );
}

/**
 * Renders an inline horizontal progress bar for CPU, RAM, or Disk utilization.
 */
function renderMeter(label, pct) {
  const safePct = Math.max(0, Math.min(100, Number(pct) || 0));
  const color = usageColor(safePct);
  return `
    <div class="meter">
      <div class="meter-text">${escapeHtml(label)}</div>
      <div class="meter-track">
        <div class="meter-fill" style="width:${safePct.toFixed(1)}%; background:${color};"></div>
      </div>
    </div>
  `;
}

/**
 * Pushes a new sample into a rolling history buffer capped at MAX_SAMPLES.
 */
function pushSample(arr, value) {
  arr.push(value);
  if (arr.length > MAX_SAMPLES) {
    arr.shift();
  }
}

/**
 * Fetches `/status` and updates KPI cards, rolling charts, and the nodes table.
 */
async function refresh() {
  try {
    const res = await fetch("/status", { cache: "no-store" });
    if (!res.ok) throw new Error(`HTTP ${res.status}`);
    const data = await res.json();

    const online = data.online_nodes || 0;
    const total = data.total_nodes || 0;
    const ratio = total > 0 ? Math.round((online / total) * 100) : 0;
    const verifiedTotal = (data.nodes || []).reduce(
      (sum, n) => sum + (n.verified_heartbeats || 0),
      0
    );

    document.getElementById("online-count").textContent = online;
    document.getElementById("online-ratio").textContent = `${ratio}% reachable`;
    document.getElementById("total-count").textContent = total;
    document.getElementById("verified-total").textContent = verifiedTotal;
    document.getElementById("rejected-count").textContent = data.rejected_heartbeats || 0;
    document.getElementById("last-updated").textContent =
      `Updated ${new Date().toLocaleTimeString()}`;

    const activeNodes = (data.nodes || []).filter((n) => n.online);
    const sampleNodes = activeNodes.length > 0 ? activeNodes : data.nodes || [];

    const avgCpu =
      sampleNodes.length > 0
        ? sampleNodes.reduce((s, n) => s + (n.cpu_usage_pct || 0), 0) / sampleNodes.length
        : 0;
    const avgRam =
      sampleNodes.length > 0
        ? sampleNodes.reduce((s, n) => s + (n.ram_usage_pct || 0), 0) / sampleNodes.length
        : 0;

    pushSample(cpuHistory, avgCpu);
    pushSample(ramHistory, avgRam);

    document.getElementById("cpu-avg-readout").textContent = `${avgCpu.toFixed(1)}%`;
    document.getElementById("ram-avg-readout").textContent = `${avgRam.toFixed(1)}%`;

    drawAreaChart(
      "cpu-chart",
      cpuHistory,
      "#38bdf8",
      "rgba(56, 189, 248, 0.28)",
      "rgba(56, 189, 248, 0.0)"
    );
    drawAreaChart(
      "ram-chart",
      ramHistory,
      "#a78bfa",
      "rgba(167, 139, 250, 0.28)",
      "rgba(167, 139, 250, 0.0)"
    );

    const tbody = document.getElementById("nodes-tbody");
    if (!data.nodes || data.nodes.length === 0) {
      tbody.innerHTML =
        '<tr><td colspan="9" class="empty-state">Waiting for signed heartbeats...</td></tr>';
      return;
    }

    tbody.innerHTML = data.nodes
      .map((n) => {
        const diskPct =
          n.disk_total_gb > 0 ? (n.disk_used_gb / n.disk_total_gb) * 100 : 0;
        const statusClass = n.online ? "status-pill status-online" : "status-pill status-offline";
        const statusText = n.online ? "ONLINE" : "OFFLINE";

        return `
          <tr>
            <td><strong>${escapeHtml(n.node_id)}</strong></td>
            <td><span class="${statusClass}">${statusText}</span></td>
            <td>${renderMeter(`${n.cpu_usage_pct.toFixed(1)}%`, n.cpu_usage_pct)}</td>
            <td>${renderMeter(`${n.ram_usage_pct.toFixed(1)}% (${n.ram_used_mb}/${n.ram_total_mb} MB)`, n.ram_usage_pct)}</td>
            <td>${renderMeter(`${n.disk_used_gb}/${n.disk_total_gb} GB`, diskPct)}</td>
            <td>${renderTargets(n.watched_targets)}</td>
            <td>${n.verified_heartbeats}</td>
            <td><code class="sig-full">${escapeHtml(n.last_signature_prefix)}</code></td>
            <td class="muted">${n.seconds_since_last}s</td>
          </tr>
        `;
      })
      .join("");
  } catch (err) {
    document.getElementById("last-updated").textContent = "Reconnecting...";
  }
}

window.addEventListener("resize", () => {
  drawAreaChart(
    "cpu-chart",
    cpuHistory,
    "#38bdf8",
    "rgba(56, 189, 248, 0.28)",
    "rgba(56, 189, 248, 0.0)"
  );
  drawAreaChart(
    "ram-chart",
    ramHistory,
    "#a78bfa",
    "rgba(167, 139, 250, 0.28)",
    "rgba(167, 139, 250, 0.0)"
  );
});

refresh();
setInterval(refresh, REFRESH_MS);