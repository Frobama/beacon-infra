# beacon-infra

Infraestructura de **Beacon**. En esta fase: entorno local con Docker Compose. Más adelante: Helm charts, manifiestos de Kubernetes y la app de demo que se rompe a propósito.

## Requisitos

Docker y Docker Compose v2, y `make`.

## Uso

```bash
make up      # crea .env si falta y levanta todo
make ps      # estado
make logs    # logs
make down    # detiene (conserva datos)
make reset   # detiene y borra datos
```

## Servicios y puertos

| Servicio | Imagen | Puerto local | Lo usa |
|---|---|---|---|
| `nats` | nats:2.10 | 4222 (cliente), 8222 (monitoreo) | Backend, Incidentes, Notificaciones |
| `alerts-db` | TimescaleDB (PG16) | 5433 | `beacon-alerts` |
| `incidents-db` | PostgreSQL 16 | 5434 | `beacon-incidents` |
| `notifications-db` | MongoDB 7 | 27017 | `beacon-notifications` |

Cada servicio tiene **su propia base de datos**; nunca se comparten tablas ni colecciones.

## Cadenas de conexión (valores por defecto)

```text
Alertas:         postgres://beacon:beacon@localhost:5433/alerts
Incidentes:      postgres://beacon:beacon@localhost:5434/incidents
Notificaciones:  mongodb://beacon:beacon@localhost:27017/notifications?authSource=admin
NATS:            nats://localhost:4222
```

Monitoreo de NATS: <http://localhost:8222>

## Hoja de ruta de este repo

- Fase 0: Docker Compose (este estado).
- Fase 1: se agregan los contenedores de cada servicio.
- Fase 3: Helm charts y despliegue en Kubernetes (kind).
- Fase 5: app de demo y RBAC para el MCP.

## Aplicaciones (Fase 1)

Las aplicaciones corren con el perfil `apps` de Compose. Asumen que los repos están como carpetas hermanas:

```
beacon/
├── beacon-infra/
├── beacon-incidents/
├── beacon-backend/
└── beacon-frontend/
```

```bash
make up-apps    # genera contratos, construye imágenes y levanta todo
make ps
make down
make alert      # envía una alerta de prueba (servicio, severidad y URL opcionales)
```

| Servicio | URL local |
|---|---|
| Frontend | <http://localhost:3000> |
| Backend GraphQL | <http://localhost:3001/graphql> |
| Incidentes (gRPC) | `localhost:9090` |
| Incidentes (actuator) | <http://localhost:8081/actuator/health> |
| Alertas HTTP | <http://localhost:8082> |
| Alertas gRPC | `localhost:9091` |
| Alertmanager (perfil `monitoring`) | <http://localhost:9093> |

`make up` sigue levantando solo bases de datos y NATS, útil para desarrollar un servicio fuera de Docker.

## Alertas y notificaciones

`make up-apps` también construye `alerts` y `notifications`. El webhook de prueba
se puede personalizar con:

```bash
./scripts/send-alert.sh [servicio] [severidad] [url-base]
# equivalente:
make alert
```

El fingerprint se deriva de servicio y severidad, por lo que repetir el envío
permite comprobar la deduplicación. Define `ALERTS_WEBHOOK_TOKEN` para enviar
un token Bearer. El canal de notificaciones se selecciona con
`NOTIFY_CHANNEL=log`, `discord` o `slack`; para los dos últimos se configura
`NOTIFY_WEBHOOK_URL`.

El perfil opcional de monitoreo levanta Alertmanager:

```bash
docker compose --profile apps --profile monitoring up -d
curl -X POST http://localhost:9093/api/v2/alerts \
  -H 'Content-Type: application/json' \
  -d '[{"labels":{"alertname":"Example","service":"checkout-api","severity":"critical"},"annotations":{"summary":"Example alert"}}]'
```

Alertmanager reenvía las alertas activas periódicamente al webhook de Alertas,
lo que permite observar la deduplicación. En Windows se recomienda usar WSL2.
