SERVICES_WITH_CONTRACTS := incidents backend alerts notifications
KIND_CLUSTER ?= beacon
K8S_SERVICES := incidents alerts notifications mcp backend frontend
GHCR_ORG := ghcr.io/frobama
IMAGE_TAG ?= local
VALUES_FILE ?= values-local.yaml
IMAGE_PULL_SECRET ?=
HELM_VALUES_ARGS = $(if $(VALUES_FILE),--values $(VALUES_FILE),)
HELM_IMAGE_ARGS = $(if $(IMAGE_TAG),--set image.tag=$(IMAGE_TAG),) $(if $(IMAGE_PULL_SECRET),--set-string imagePullSecrets[0]=$(IMAGE_PULL_SECRET),)

.PHONY: up up-apps prepare down reset ps logs env alert k8s-up k8s-down k8s-deploy k8s-status k8s-logs k8s-load charts-lint

env: ## Crea .env a partir de .env.example si no existe
	@test -f .env || cp .env.example .env

up: env ## Levanta solo bases de datos y NATS
	docker compose up -d --wait

prepare: ## Genera los stubs de contratos en los repos que los necesitan
	@for s in $(SERVICES_WITH_CONTRACTS); do \
		echo "==> proto: beacon-$$s"; \
		"$(MAKE)" -C ../beacon-$$s proto || exit 1; \
	done

up-apps: env prepare ## Construye y levanta infraestructura + aplicaciones
	docker compose --profile apps up -d --build --wait

down: ## Detiene todo (conserva los datos)
	docker compose --profile apps down

reset: ## Detiene todo y BORRA los datos
	docker compose --profile apps down -v

ps: ## Estado de los contenedores
	docker compose --profile apps ps

logs: ## Logs en vivo
	docker compose --profile apps logs -f

alert: ## Envía una alerta de prueba a Alertas
	@scripts/send-alert.sh

k8s-up: ## Crea el cluster kind e instala Ingress y metrics-server
	kind create cluster --name $(KIND_CLUSTER) --config kind/kind-config.yaml
	kubectl apply -f k8s/namespaces.yaml
	kubectl apply -f https://raw.githubusercontent.com/kubernetes/ingress-nginx/controller-v1.12.1/deploy/static/provider/kind/deploy.yaml
	kubectl rollout status deployment/ingress-nginx-controller -n ingress-nginx --timeout=180s
	kubectl apply -f https://github.com/kubernetes-sigs/metrics-server/releases/download/v0.7.2/components.yaml
	kubectl patch deployment metrics-server -n kube-system --type=json -p='[{"op":"add","path":"/spec/template/spec/containers/0/args/-","value":"--kubelet-insecure-tls"}]'

k8s-down: ## Elimina el cluster kind (incluidos sus volúmenes locales)
	kind delete cluster --name $(KIND_CLUSTER)

k8s-deploy: ## Despliega bases, mensajería y aplicaciones mediante Helm
	kubectl apply -f k8s/namespaces.yaml
	scripts/k8s-secrets.sh
	@for chart in backend frontend incidents alerts notifications mcp; do helm dependency build charts/$$chart || exit 1; done
	helm upgrade --install data charts/data --namespace data $(HELM_VALUES_ARGS) --wait --timeout 5m
	@for database in incidents-db alerts-db notifications-db; do kubectl rollout status statefulset/$$database -n data --timeout=300s || exit 1; done
	helm upgrade --install nats charts/nats --namespace messaging $(HELM_VALUES_ARGS) --wait --timeout 5m
	kubectl rollout status deployment/nats -n messaging --timeout=300s
	@for service in incidents alerts notifications mcp backend frontend; do \
		helm upgrade --install "$$service" "charts/$$service" --namespace beacon $(HELM_VALUES_ARGS) $(HELM_IMAGE_ARGS) --wait --timeout 5m || exit 1; \
	done
	kubectl apply -f k8s/netpol-mcp.yaml

k8s-status: ## Muestra pods, servicios e ingress de los namespaces Beacon
	kubectl get pods,services,ingress -n beacon
	kubectl get pods,services -n data
	kubectl get pods,services -n messaging

k8s-logs: ## Muestra logs: make k8s-logs svc=backend
	@test -n "$(svc)" || (echo "Uso: make k8s-logs svc=<nombre>" >&2; exit 2)
	kubectl logs -n beacon -l app.kubernetes.io/instance=$(svc) --all-containers --tail=100 -f

k8s-load: prepare ## Construye las imágenes locales y las carga en kind
	@for service in $(K8S_SERVICES); do \
		docker build -t $(GHCR_ORG)/beacon-$$service:$(IMAGE_TAG) ../beacon-$$service || exit 1; \
	done
	kind load docker-image --name $(KIND_CLUSTER) $(foreach service,$(K8S_SERVICES),$(GHCR_ORG)/beacon-$(service):$(IMAGE_TAG))

charts-lint: ## Valida todos los charts y el esquema de los manifiestos
	@for chart in backend frontend incidents alerts notifications mcp; do helm dependency build charts/$$chart || exit 1; done
	@for chart in charts/*; do \
		helm lint "$$chart" || exit 1; \
		if [ "$$(basename "$$chart")" != "beacon-lib" ]; then \
			helm template "$$(basename "$${chart}")" "$$chart" --values values-local.yaml >/tmp/beacon-chart.yaml || exit 1; \
			kubeconform -strict /tmp/beacon-chart.yaml || exit 1; \
		fi; \
	done
