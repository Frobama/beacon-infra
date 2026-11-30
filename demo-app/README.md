# Beacon demo app

Minimal workload used by the phase 5A diagnosis scenarios. It responds on port
`8080` and exposes `/healthz`, `/livez` and `/readyz`.

## Failure modes

| `FAILURE_MODE` | Behaviour | What the MCP should report |
| --- | --- | --- |
| `none` | Healthy process | No findings |
| `oom` | Allocates 8 MiB every 200 ms until killed | `OOMKilled` |
| `crash` | Exits with code 1 after `CRASH_AFTER_MS` | `CrashLoopBackOff` |
| `latency` | Delays responses by `LATENCY_MS` | Readiness / latency signals |

An image with an invalid tag (see `make demo-break-image`) produces
`ImagePullBackOff` without a second build.

## Run locally

```sh
docker build -t ghcr.io/frobama/beacon-demo-app:local .
docker run --rm -p 8080:8080 -e FAILURE_MODE=oom -m 128m ghcr.io/frobama/beacon-demo-app:local
```