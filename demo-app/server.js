// Beacon demo workload.
//
// A tiny dependency-free HTTP server used by the phase 5A diagnosis scenarios.
// The failure mode is selected with the FAILURE_MODE environment variable so the
// same image can simulate the problems the MCP is expected to detect:
//
//   none     healthy process (default)
//   oom      slowly allocates memory until the container is OOMKilled
//   crash    exits with code 1 after CRASH_AFTER_MS, producing CrashLoopBackOff
//   latency  responds slowly, useful for timeout / readiness experiments
//
// The image variant with a broken tag (see `make demo-break-image`) exercises
// the ImagePullBackOff detection without needing a different build.

import http from 'node:http';

const PORT = Number(process.env.PORT ?? 8080);
const FAILURE_MODE = String(process.env.FAILURE_MODE ?? 'none').toLowerCase();
const OOM_AFTER_MS = Number(process.env.OOM_AFTER_MS ?? 5000);
const CRASH_AFTER_MS = Number(process.env.CRASH_AFTER_MS ?? 5000);
const LATENCY_MS = Number(process.env.LATENCY_MS ?? 1500);
const VERSION = String(process.env.APP_VERSION ?? 'dev');
const SERVICE = String(process.env.APP_SERVICE ?? 'demo-app');

// Large chunks are kept referenced so the garbage collector cannot reclaim them.
const allocations = [];

function startAllocating() {
  const chunk = 8 * 1024 * 1024; // 8 MiB per tick
  const timer = setInterval(() => {
    allocations.push(Buffer.alloc(chunk, 0x61));
    const total = allocations.length * (chunk / (1024 * 1024));
    console.log(`[demo-app] allocated ${total} MiB (mode=oom)`);
  }, 200);
  timer.unref();
}

if (FAILURE_MODE === 'crash') {
  console.error(`[demo-app] crash mode: exiting with code 1 in ${CRASH_AFTER_MS}ms`);
  setTimeout(() => process.exit(1), CRASH_AFTER_MS).unref();
}

if (FAILURE_MODE === 'oom') {
  console.log(`[demo-app] oom mode: allocating after ${OOM_AFTER_MS}ms`);
  setTimeout(startAllocating, OOM_AFTER_MS).unref();
}

function sendJson(res, status, body) {
  const payload = JSON.stringify(body);
  res.writeHead(status, {
    'Content-Type': 'application/json',
    'Content-Length': Buffer.byteLength(payload),
  });
  res.end(payload);
}

const server = http.createServer((req, res) => {
  const path = (req.url ?? '/').split('?')[0];

  if (path === '/healthz' || path === '/livez' || path === '/readyz') {
    sendJson(res, 200, {
      status: 'ok',
      service: SERVICE,
      mode: FAILURE_MODE,
      version: VERSION,
    });
    return;
  }

  const body = {
    service: SERVICE,
    mode: FAILURE_MODE,
    version: VERSION,
    path,
  };

  if (FAILURE_MODE === 'latency') {
    setTimeout(() => sendJson(res, 200, body), LATENCY_MS).unref();
    return;
  }

  sendJson(res, 200, body);
});

server.listen(PORT, () => {
  console.log(`[demo-app] listening on :${PORT} mode=${FAILURE_MODE} version=${VERSION}`);
});

function shutdown(signal) {
  console.log(`[demo-app] received ${signal}, shutting down`);
  server.close(() => process.exit(0));
}

process.on('SIGTERM', () => shutdown('SIGTERM'));
process.on('SIGINT', () => shutdown('SIGINT'));