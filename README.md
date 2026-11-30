# beacon-infra

Infraestructura de **Beacon**. El repo mantiene Docker Compose para desarrollo y charts de Helm para el despliegue local en Kubernetes con `kind`.

## Requisitos

Docker con al menos 6 GB asignables (8 GB recomendados), Docker Compose v2 y `make`.
Para Kubernetes se requieren además `kind`, `kubectl`, Helm 3 y `kubeconform`.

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
- Fase 5: app de demo, RBAC del MCP y ejecución de runbooks con aprobación.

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

## Kubernetes local (Fase 3)

Los charts crean los namespaces `beacon`, `data`, `messaging`, `demo-apps` y `observability`. Los valores de aplicación están en `charts/`; `charts/beacon-lib` comparte las plantillas de Deployments, Services, probes, Ingress, ServiceAccounts, HPA y PodDisruptionBudget.

```bash
make k8s-up       # crea kind, instala ingress-nginx y metrics-server
make k8s-load     # genera contratos, construye las cinco imágenes hermanas y las carga en kind
make k8s-deploy   # crea Secrets locales y despliega bases, NATS y aplicaciones con Helm
make k8s-status
make k8s-logs svc=backend
make k8s-down     # elimina el cluster y sus volúmenes locales
make charts-lint  # helm lint/template y kubeconform
```

`make k8s-load` supone que los cinco repositorios de aplicación están como carpetas hermanas y que sus Dockerfiles/comandos de migración ya implementan la interfaz de Fase 3. En particular, el Job de Alertas invoca `./alerts migrate`. El tag local predeterminado es `local`; se puede cambiar con `IMAGE_TAG=<tag>`.

El despliegue integrado queda condicionado a que `beacon-contracts` publique `v0.3.0` y los repos de Incidentes, Alertas y Notificaciones entreguen sus probes, imágenes y migraciones de Fase 3. Este repositorio configura sus charts/workflows, pero no sustituye esos cambios.

El script `scripts/k8s-secrets.sh` crea Secrets dentro del cluster; no almacena credenciales en los charts ni en `values-local.yaml`. Si no se proporcionan variables, crea credenciales de desarrollo local que no deben reutilizarse fuera de kind. El token del webhook también es local; configura `ALERTS_WEBHOOK_TOKEN` para reemplazarlo.

| Host local | Destino |
|---|---|
| <http://beacon.localtest.me> | Frontend |
| <http://beacon.localtest.me/graphql> | GraphQL HTTP y WebSocket |
| <http://alerts.localtest.me/webhooks/alertmanager> | Webhook de Alertas |

`localtest.me` apunta a `127.0.0.1`; no hace falta editar el archivo `hosts`. El cluster ocupa los puertos 80 y 443 del host. `make k8s-down` borra el cluster y sus volúmenes locales.

### Publicación y CI

Los workflows reutilizables de calidad e imagen están en `.github/workflows/`. Los repos de aplicación los llaman por `workflow_call`; una publicación en `main`/`master` genera tags `sha-<7>`, `main` y, al publicar un tag Git, `vX.Y.Z`. El tag del chart no es `latest`.

Para avisos entre repos, configura el secreto de organización `INFRA_DISPATCH_TOKEN` con permisos mínimos para `repository_dispatch` en `beacon-infra`. El workflow crea un PR que actualiza el chart del servicio. El workflow `End-to-end test in kind` corre al actualizar `main`/`master` y manualmente; configura `GHCR_READ_TOKEN` si los paquetes GHCR son privados.

Los charts se validan con `helm lint`, `helm template`, `kubeconform` y Trivy. La prueba kind usa las versiones de imagen ya fijadas en los values de cada chart y envía una alerta por Ingress antes de consultar GraphQL.

### Topología Kubernetes

```mermaid
flowchart LR
  Browser --> Ingress
  Ingress -->|/| Frontend
  Ingress -->|/graphql HTTP + WS| Backend
  Ingress -->|/webhooks/alertmanager| Alerts
  Backend -->|gRPC| Incidents
  Backend -->|gRPC| Alerts
  Incidents --> NATS
  Alerts --> NATS
  Notifications --> NATS
  Incidents --> IncidentsDB
  Alerts --> AlertsDB
  Notifications --> NotificationsDB
```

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

## Demo y diagnóstico de solo lectura (Fase 5A)

`demo-app` es un workload mínimo que simula fallas para probar el diagnóstico del
MCP sobre el cluster. El chart `charts/demo-app` lo despliega en el namespace
`demo-apps`; `charts/observability` levanta Prometheus, Alertmanager y
kube-state-metrics para generar alertas reales a partir del estado del Deployment.

```bash
make k8s-up && make k8s-load && make k8s-deploy
make demo-image && make demo-up && make obs-up
make demo-break-oom      # OOMKilled
make demo-break-image    # ImagePullBackOff
make demo-break-crash    # CrashLoopBackOff
make demo-fix            # vuelve a estado sano
make obs-down            # elimina el stack de observabilidad
```

El chart de observabilidad define reglas para `demo-apps` que cubren reinicios en
bucle, `OOMKilled`, pods que no quedan listos, fallos de descarga de imagen y
réplicas por debajo de las deseadas. Cada alerta lleva las etiquetas `service`
(igual al nombre del Deployment) y `severity`, y Alertmanager la envía al webhook
de Alertas con el token Bearer del Secret `alerts-webhook-token` (namespace
`observability`), que crea `scripts/k8s-secrets.sh`. Con el incidente creado, el
detalle en el frontend muestra el panel "Diagnóstico del cluster".

Modelo de seguridad (5A): el ServiceAccount del MCP recibe un Role por namespace con
`get/list/watch` sobre pods, logs, events, services, deployments y replicasets, y
no tiene acceso a secrets. kube-state-metrics usa un ClusterRole de solo lectura
que también excluye secrets y configmaps. La fase 5B amplía este Role con los
verbos mínimos de escritura; ver la sección siguiente.

El stack de observabilidad es solo para Kubernetes (kube-state-metrics lee la API
del cluster). Para probar el flujo de alertas sin Prometheus usa `make alert` o
`./scripts/send-alert.sh demo-app warning`.

## Runbooks, aprobaciones y ejecución (Fase 5B)

La 5B convierte el diagnóstico en acciones: el MCP ejecuta un catálogo cerrado de
runbooks, siempre con aprobación humana, token firmado y auditoría en el timeline.

### Autenticación mínima

El backend habilita autenticación cuando existen `JWT_SECRET` y `AUTH_USERS`
(ambos los crea `scripts/k8s-secrets.sh`). En el clúster local se crean tres
usuarios de demo:

| Usuario | Contraseña | Roles |
|---|---|---|
| `viewer` | `viewer` | viewer |
| `operator` | `operator` | viewer, operator |
| `approver` | `approver` | viewer, approver |

Cámbialos con `AUTH_USERS='[{"username":"..."}]' scripts/k8s-secrets.sh`. Sin
`JWT_SECRET` ni `AUTH_USERS` el backend usa el usuario sintético `demo` con todos
los roles (cómodo para desarrollo, no para probar la aprobación). En Docker
Compose la autenticación está desactivada por defecto; exporta `JWT_SECRET` y
`AUTH_USERS` para activarla.

### Flujo paso a paso

1. Rompe la demo: `make demo-break-image` (o `make demo-break-oom`).
2. Entra en <http://beacon.localtest.me> como `operator`, abre el incidente y
   pulsa "Diagnosticar".
3. En "Runbooks" elige `rollback_deployment` (o el recomendado), ajusta los
   parámetros y pulsa "Solicitar".
4. Entra como `approver` (o abre `/approvals`), revisa el comando equivalente de
   `kubectl` y aprueba. Para riesgo alto hay que escribir el nombre del
   deployment.
5. La ejecución pasa a `RUNNING` y luego a `SUCCEEDED` (o `FAILED`) y muestra el
   estado antes y después y el resultado de la verificación del rollout.
6. El timeline del incidente registra quién pidió, quién aprobó y el resultado.

La prueba automatizada equivalente se ejecuta con `scripts/e2e-runbook.sh`
(también forma parte de `kind-e2e.yml`).

### Verificar los límites de seguridad

```bash
make verify-rbac     # kubectl auth can-i impersonando el SA del MCP
make netpol-check    # un pod ajeno no puede alcanzar el MCP
```

`make verify-rbac` comprueba que el ServiceAccount del MCP puede leer
pods/logs/eventos/servicios y deployments/replicasets, parchear deployments y el
subrecurso `deployments/scale`, y que **no** puede leer secretos ni configmaps,
borrar recursos, salir de `demo-apps` ni usar permisos de clúster.

`make netpol-check` solo pasa si el CNI aplica NetworkPolicy. **kindnet (el CNI
por defecto de kind) no las aplica**; para probarlas de verdad hay que crear el
clúster con Calico o Cilium. Mientras no se haga, las políticas quedan aplicadas
pero sin efecto. La prueba de punta a punta en CI ejecuta esta comprobación solo
si existe la variable de repositorio `BEACON_NETPOL_CNI=calico`.

### Modelo de seguridad de la 5B

- **RBAC mínimo** por namespace (Role `mcp-runbook`): lectura de evidencia y solo
  `patch` de deployments y `deployments/scale`; sin secrets, configmaps, deletes
  ni permisos de clúster. Se puede volver a solo lectura con
  `--set rbac.writeEnabled=false`.
- **Lista cerrada** de runbooks validada dos veces (backend y MCP) contra el
  esquema y contra el estado real del clúster; solo workloads con
  `beacon.io/managed=true` en `demo-apps`.
- **Aprobación** con cuatro ojos, token HMAC de vida corta y uso único; el MCP
  rechaza tokens reutilizados o vencidos.
- **NetworkPolicy**: solo el backend entra al MCP; el MCP solo sale a DNS, a la
  API de Kubernetes y, si se configura, al LLM (`k8s/netpol-mcp.yaml`).
- **Secretos fuera de Git** (`mcp-app`, `backend-app`): `MCP_API_TOKEN`,
  `MCP_APPROVAL_SECRET`, `JWT_SECRET`, `AUTH_USERS` y `GEMINI_API_KEY` opcional.
- **Interruptor general** `RUNBOOKS_ENABLED=false` en el chart del MCP: apaga la
  ejecución y deja el diagnóstico funcionando.

### Variables nuevas

| Variable | Dónde | Valor por defecto |
|---|---|---|
| `RUNBOOKS_ENABLED` | MCP | `true` |
| `MCP_APPROVAL_SECRET` | MCP y backend | secreto local `mcp-app/approval-secret` |
| `RUNBOOK_APPROVAL_TOKEN_TTL_SECONDS` | backend | `120` |
| `MCP_RUNBOOK_TIMEOUT_MS` | backend | `120000` (mayor que el timeout de rollout del MCP) |
| `JWT_SECRET` | backend | secreto local `backend-app/jwt-secret` |
| `JWT_EXPIRES_IN_SECONDS` | backend | `3600` |
| `AUTH_USERS` | backend | secreto local `backend-app/auth-users` |

### Restaurar el estado

```bash
make demo-fix     # vuelve a la app sana (failureMode=none)
make demo-up      # redespliega la revisión sana
make obs-down     # elimina el stack de observabilidad
```
