# Microservice on Kubernetes with CI/CD

This is a personal DevOps project. It demonstrates a microservice-based AI API gateway platform deployed to a single-node k3s cluster on AWS, provisioned with Terraform and served at **https://tokenaiku.my.id**.

Public traffic takes the direct path: a DNS `A` record points to the Elastic IP of a NAT instance in the public subnet, and that instance uses `iptables` DNAT to forward ports 80/443 to the private appserver running Traefik. Cloudflare Tunnel is available as an optional alternative.

## Project Overview

- **Infrastructure as Code (IaC):** Terraform provisions a custom VPC (`10.30.0.0/16`) with a public subnet for a NAT instance and a private subnet for the appserver and monitoring host. It also creates security groups, an Internet Gateway, VPC interface endpoints for AWS Systems Manager (SSM), and an IAM instance profile so the instances can be reached without opening SSH or the Kubernetes API to the internet.

- **Application:** An AI API gateway platform with four services:
  - `frontend-service` — React + Vite dashboard served by nginx (login, dashboard, API keys, logs, playground, docs).
  - `api-service` — Express + Prisma API for JWT authentication, API key management, and analytics.
  - `gateway-service` — OpenAI-compatible `/v1/chat/completions` endpoint with API-key validation and Redis-backed rate limiting.
  - `worker-service` — RabbitMQ consumer that stores request logs in PostgreSQL.
  - Data layer: PostgreSQL (StatefulSet + PVC), Redis, and RabbitMQ.

- **Deployment:** Kubernetes manifests in `clusters/apps/` (Flux-managed) and `kubernetes_manual/` (datastores and bootstrap) run the platform in the `microservice-app` namespace with health probes and resource limits. Traefik (bundled with k3s) routes `/`, `/api`, and `/v1` and terminates TLS on the single node. The node has no public IP: the NAT instance receives public HTTP/HTTPS and forwards it to Traefik. An optional `cloudflared` Deployment can expose the same app outbound-only through Cloudflare.

- **CI/CD:** GitHub Actions builds and tests the services, runs SonarQube and (for API/Gateway) Trivy, then pushes images to Docker Hub as `wiraaja1/microservice-on-kube-with-cicd-*`. There is **no automated deploy step yet**: Flux reconciles application/ingress manifests from `clusters/`, while datastore manifests in `kubernetes_manual/` are still applied manually. See [CI/CD Pipeline](#cicd-pipeline) and the [priority roadmap](#smart-platform-roadmap-prioritized).

- **Security:** Private subnets, no SSH or Kubernetes API inbound rules, SSM Session Manager for admin access, Kubernetes Secrets for database/JWT/TLS credentials, API-key authentication, and Redis-based rate limiting. The origin certificate is self-signed for `tokenaiku.my.id`; a trusted certificate (Let's Encrypt or a Cloudflare Origin Certificate) is the next step.

- **Monitoring:** Terraform provisions a separate monitoring EC2 instance in the private subnet, reachable only through SSM. The `monitoring/` directory is still empty; a full Prometheus/Grafana stack is not included yet.

## Pipeline Architecture

![System architecture](./asset/image/System-Architecture.png)

#### Infrastructure (AWS with Terraform)

- Custom VPC `10.30.0.0/16` with public subnet `10.30.1.0/24` and private subnet `10.30.10.0/24`.
- NAT instance (t3.micro, private IP `10.30.1.151`) with an Elastic IP (`15.232.223.13`). It provides outbound internet access for the private subnet (image pulls, package installs) and forwards inbound public traffic to the appserver.
- The NAT instance runs `iptables`, which:
  - enables `net.ipv4.ip_forward` permanently (`/etc/sysctl.d/99-nat-forward.conf` and `/etc/sysctl.conf`);
  - keeps `POSTROUTING MASQUERADE` for `10.30.10.0/24` so the private subnet can reach the internet;
  - adds `PREROUTING` DNAT rules for TCP `:80` and `:443` to `10.30.10.234:80/443` (the appserver). The rules are scoped with `! -s 10.30.0.0/16`, so outbound HTTP/HTTPS from the node itself is not redirected back to Traefik;
  - adds matching `FORWARD ACCEPT` rules and persists everything with `netfilter-persistent save`.
- These rules are applied to the running instance through SSM and persisted in `/etc/iptables/rules.v4`; they are **not** currently declared as Terraform `user_data`. Full details, verification, and an idempotent re-apply script are in [`docs/jaringan.md`](docs/jaringan.md).
- `appserver` (k3s) at `10.30.10.234` and `monitoring` EC2 instances live in the private subnet with no public IP.
- Security groups allow `:80`/`:443` to the NAT instance and from the NAT instance to the appserver only; there is no SSH or Kubernetes API inbound rule.
- SSM interface endpoints (`ssm`, `ssmmessages`, `ec2messages`) plus an IAM instance profile allow admin access through SSM port forwarding. No bastion and no SSH port are used.
- Terraform configuration lives in `terraform/`; `terraform/modules/` contains module scaffolding that is currently empty (resources are declared directly in `main.tf`).

#### Application Deployment (Kubernetes)

- Namespace: `microservice-app`.
- Deployments: `frontend`, `api-service`, `gateway-service`, `worker-service` (scaled to `0` by default), plus `redis`; RabbitMQ is optional and currently disabled under `kubernetes_manual/_disabled/`.
- PostgreSQL runs as a StatefulSet with a PersistentVolumeClaim; database manifests live in `kubernetes_manual/database/` and are not yet Flux-managed.
- Services are `ClusterIP`; Traefik Ingress exposes three paths:

  | Path | Backend |
  |---|---|
  | `/` | `frontend-service:80` |
  | `/api` | `apiservice-service:4000` |
  | `/v1` | `gatewayservice-service:5000` |

- Readiness/liveness probes and resource requests/limits are configured for the application deployments; Redis also has health probes. PostgreSQL has neither limits nor an automated backup/restore yet.
- `cloudflared` runs in the `cloudflare-tunnel` namespace and is **optional**: it connects outbound to Cloudflare and forwards `tokenaiku.my.id` to Traefik. The Deployment is scaled to `0` because the public path uses DNS + NAT DNAT instead, and it needs a `cloudflare-tunnel-token` Secret before it can start.
- TLS for the three Ingresses uses `tls.crt` / `tls.key` from `apiservice-secret`. The current pair is self-signed for `tokenaiku.my.id` and `www.tokenaiku.my.id`, so browsers show a certificate warning until a trusted certificate is installed.

#### Request Flow

1. Browser or API client resolves `tokenaiku.my.id` (DNS `A` record) to the NAT Elastic IP `15.232.223.13`.
2. The NAT instance DNATs TCP `:80`/`:443` to the appserver at `10.30.10.234`, where Traefik accepts the connection. Port 80 is answered with a `308` redirect to HTTPS.
3. Traefik terminates TLS and routes `/` to the frontend, `/api` to `api-service`, and `/v1` to `gateway-service`.
4. `api-service` reads and writes users, API keys, and analytics data in PostgreSQL, and syncs API keys to Redis.
5. `gateway-service` validates the `x-api-key` header against Redis and applies a per-key rate limit.
6. `gateway-service` can publish request logs to RabbitMQ; the optional `worker-service` consumes them and writes them to PostgreSQL.

> Optional path: with a tunnel token, `cloudflared` connects outbound to Cloudflare and forwards the same hostname to `traefik.kube-system.svc.cluster.local:443`, so no inbound NAT rule is required.

#### CI/CD Pipeline

CI runs in GitHub Actions via one reusable workflow (`.github/workflows/ci-template.yaml`) called by four service workflows. Triggers: `push`/`pull_request` to `main` filtered per service path, plus `workflow_dispatch`.

| Service workflow | Tests | SonarQube | Trivy image scan | Push image | Deploy |
|---|---|---|---|---|---|
| `ci-api-service.yaml` | ✅ | ✅ | ✅ | ✅ | ❌ |
| `ci-gateway-service.yaml` | ✅ | ✅ | ✅ | ✅ | ❌ |
| `ci-worker-service.yaml` | ❌ | ✅ | ❌ | ✅ | ❌ |
| `ci-frontend-service.yaml` | ❌ | ✅ | ❌ | ✅ | ❌ |

Pipeline steps: checkout (`fetch-depth: 0`) → Node 22 setup with npm cache → `npm ci` (frontend uses `--legacy-peer-deps`) → optional Prisma generate / build / syntax check → optional `npm test -- --ci --coverage` → SonarCloud scan → Docker login → local image build tagged `:scan` → optional Trivy scan (`CRITICAL,HIGH`, fail on findings) → rebuild and push `:${github.sha}` and `:latest`.

**What is not automated:** deployment, rollout verification, rollback, environment promotion (dev/stage/prod), lint, dependency/SCA scan, Docker layer caching, coverage thresholds/artifacts, quality-gate enforcement, and failure notifications. `docs/cicd-api-service.md` describes a deploy job and coverage artifact upload that are **aspirational** — they are not in the current workflows.

Deploy and rollback remain manual:

```bash
kubectl apply -f kubernetes_manual/<component>          # datastore/manual components
kubectl -n microservice-app rollout status deployment/<name>
kubectl -n microservice-app rollout undo deployment/<name>
```

Flux Kustomizations in `clusters/dev-clust/flux-system/` reconcile `clusters/apps` and `clusters/infrastructure`; there is no Flux `ImageUpdateAutomation`, so image tags in Git are updated manually.

#### Security (DevSecOps)

- Network isolation: the appserver and monitoring host have no public IP. Only the NAT instance is internet-facing, and it forwards just TCP `:80`/`:443` to the appserver. Outbound traffic from the node is masqueraded and deliberately excluded from the DNAT rules.
- Admin access through AWS SSM Session Manager and IAM; no SSH key or public Kubernetes API endpoint is exposed.
- Secrets are injected through Kubernetes Secrets. **Existing debt:** base64 secret manifests are committed under `kubernetes_manual/*/*-secret.yaml` (the `.gitignore` pattern covers `kubernetes/**`, a directory that no longer exists). Rotate those values and migrate to SOPS/Sealed Secrets or External Secrets before treating this as production-ready. `.gitignore` does cover `*.kubeconfig`, `terraform.tfstate`, `terraform.tfvars`, and `.env` files.
- Application security: bcrypt password hashing, JWT authentication, API-key validation, and rate limiting.
- SAST (SonarQube) and container image scanning (Trivy, API/Gateway only) already run in CI. Next: dependency/SCA scanning, lint gates, quality-gate enforcement, NetworkPolicies, non-root containers, and encrypted secret management.

#### Monitoring

- A dedicated monitoring EC2 instance is provisioned by Terraform in the private subnet.
- It is reachable only through SSM Session Manager.
- Kubernetes probes provide basic health checks, and logs are available with `kubectl logs`.
- Prometheus/Grafana, log aggregation, traces, and alerting are the next P1 milestone (see the [priority roadmap](#smart-platform-roadmap-prioritized)); the monitoring host is ready for them.

## Smart Platform Roadmap (Prioritized)

This roadmap maps the target role's scope to this repository and orders the work by operational leverage: fix the foundations and production gaps first, then scale the agent platform, then explore new ecosystem advances. Statuses below come from an audit of `.github/workflows/`, `apps/`, `clusters/`, `kubernetes_manual/`, `terraform/`, and `docs/cicd-api-service.md`.

### Current baseline

| Capability from the target scope | Today | Priority |
|---|---|---|
| Agent runtime, toolchains, memory, orchestration, logging, planning, sandboxing | Not implemented. `/v1/chat/completions` in `apps/gateway-service/src/routes/proxy.routes.js` is a 200 ms mock response; no model SDK, tool calling, or agent loop. | **P0** |
| Collaboration on real-world AI use cases | No documented use-case intake, owners, or success metrics. | **P0** |
| Python (primary) / Go (plus) | Repository is Node.js 22 + React only; no `.py` or Go source. | **P0** |
| CI automation | GitHub Actions: install/build, Prisma, tests for API/Gateway, SonarQube, Trivy for API/Gateway, Docker Hub push. | **P1** (harden) |
| CD automation | No deploy/rollback job. Flux manages apps + ingress only; datastore manifests are manual. Docs overstate the pipeline. | **P0** |
| Reliability & observability | Probes and `kubectl logs` only. No Prometheus/Grafana/OTel, SLOs, alerting, runbooks, or incident flow. `monitoring/` is empty. | **P1** |
| Vector stores / RAG | None. Postgres schema has only users, API keys, and request logs. | **P1** (use-case driven) |
| Middleware (Postgres, Redis, queues) | Present, but RabbitMQ/worker are disabled, Postgres has no limits/backup, Redis has no persistence in-cluster. | **P1** |
| Performance, capacity, load/stress tests | No profiling, budgets, HPA/VPA/PDB, or k6/Locust tests. Single k3s node, fixed-size EC2. | **P2** |
| Automated technical ops | Manual deploy, manual NAT recovery, manual migrations; no agent-assisted workflows yet. | **P2** |
| Cross-layer troubleshooting | Docs exist for network and kubectl access; no consolidated incident/runbook playbook. | **P2** |

### CI/CD analysis — the concrete gaps

- **Working:** reusable `ci-template.yaml` + four callers; Node 22, `npm ci`, Prisma generate, build/syntax checks, Jest for API and Gateway (66 test cases), SonarCloud scan, Trivy scan for API/Gateway, Docker Hub push with `:sha` and `:latest`, concurrency cancellation.
- **Broken or absent:** no deploy/rollout/rollback job; lint not enforced; no SCA/dependency scan or Dependabot; no coverage threshold or artifact; Sonar quality gate not awaited; Trivy disabled for Worker/Frontend and pinned to `@master`; image built twice (scan then push) with no layer cache; no environment promotion or failure notifications.
- **Documentation drift:** `docs/cicd-api-service.md` describes a deploy job, `ci-api-service.yml` (actual file is `.yaml`), and coverage upload that do not exist; `README.md` previously pointed at the removed `kubernetes/` directory.
- **Security debt:** base64 Secret manifests are committed in `kubernetes_manual/`; app pods run as root with no `securityContext` or NetworkPolicy.

**Execution order:** (1) close delivery/security/docs debt, (2) ship the Python agent runtime + real model call + one end-to-end use case, (3) add metrics/logs/traces and SLO alerts, (4) add RAG/middleware hardening where a use case needs it, (5) run load/capacity tests, (6) automate operations with agent-assisted workflows.

### P0 — Close delivery, security, and documentation debt

- **Automated CD:** make CI promote an immutable image tag into Git and let Flux reconcile it (Flux `ImageUpdateAutomation`, or a workflow that commits the tag), or run `kubectl set image` + `rollout status` over SSM. Add automatic rollback on failed rollout.
- **CI hardening:** add lint gates, dependency/SCA scanning, coverage threshold + artifacts, Sonar quality-gate wait, Trivy for all services, pin actions to SHAs, and enable Docker layer caching. Remove the scan-then-rebuild duplication.
- **Secrets:** rotate the values in `kubernetes_manual/*/*-secret.yaml`, remove them from Git history/current tree, and adopt SOPS/Sealed Secrets or External Secrets. Add `.gitignore` coverage for `kubernetes_manual/**/*-secret.yaml`.
- **Pod hardening:** add `securityContext` (`runAsNonRoot`, drop capabilities, read-only root where possible), NetworkPolicies, and Pod Security Admission labels.
- **Docs truth:** align `docs/cicd-api-service.md` with the actual workflow (`.yaml`, no deploy/coverage-upload job) and keep `README.md` paths current (`clusters/`, `kubernetes_manual/`).

### P0 — Design & build the Smart Platform core (highest priority)
Status: ❌ not started (the gateway is a mock). **Language plan:** introduce a Python (FastAPI) `agent-service` as the primary agent runtime — this also closes the Python requirement — while keeping the Node gateway for auth/rate limiting; Go can be evaluated later for latency-sensitive tools.

- **Agent runtimes**: standardize how agents execute (local dev vs cluster), define service boundaries for agent workers, lifecycle management, timeouts, and failure handling. Replace the mock response in `gateway-service` with a real provider call and proxy it to the Python agent runtime.
- **Toolchains**: define a typed tool interface (schemas, validation, authz), tool registry/allowlist, and execution adapters (HTTP, DB, internal APIs). Keep tools observable and testable.
- **Memory**: establish short-term (conversation/request scoped) and long-term memory strategy; document data ownership, retention, and privacy boundaries. Plan integration points for vector stores when retrieval is needed.
- **Orchestration**: design explicit workflows (deterministic steps first, then agentic loops) with clear state transitions, retries, idempotency, and fallbacks. Prefer inspectable graphs/pipelines before complex autonomy.
- **Structured logging**: consistent JSON logs, correlation IDs across `api-service`, `gateway-service`, `worker-service`, and agent components; make prompts/outputs redaction-safe and policy-aware.
- **Planning**: add task decomposition and plan representation (even if simple) with checkpoints; record plan steps in logs/traces for debuggability.
- **Sandboxing**: isolate tool execution and any code/eval paths; constrain filesystem/network; define resource limits and admission rules before enabling powerful tools.

### P0 — Collaboration & real-world use cases (parallel track)
- Work with **tech and non-tech** stakeholders to land scoped AI use cases (intake, success metrics, safety constraints, rollout plan).
- Ship thin vertical slices (one use case end-to-end) before expanding the platform surface area.
- Keep a healthy balance: every platform feature ships with an operational artifact (dashboard, alert, or runbook), so feature delivery and running the service reinforce each other.

### P1 — Internal agent adoption in engineering infra (replace manual ops gradually)
- Identify high-volume operational tasks (triage, runbook execution, change validation, incident notes) and introduce agent-assisted workflows with human-in-the-loop approvals.
- Capture SOPs as executable playbooks/tools so agents operate on the same controls as humans (RBAC, audit logs).

### P1 — Platform reliability & observability (production-ready)
- **Metrics**: define SLO-oriented metrics (latency, error rate, saturation) for gateways and agent steps; export Prometheus metrics and build Grafana dashboards (monitoring host or in-cluster as designed).
- **Logs & traces**: structured logs plus distributed tracing across request → gateway → tools → model calls; standardize trace context propagation.
- **Alerting & incident response**: actionable alerts, runbooks, severity levels, and post-incident review loop. Tie alerts to symptoms, not just raw resource thresholds.
- **Debuggability**: reproducible traces of agent decisions (inputs, tool calls, outputs summaries), feature flags for safe rollback of behaviors.
- **Cloud-native hygiene**: apply twelve-factor principles — config via env/Secrets, stateless services, graceful shutdown, logs as event streams, and declarative rollout/rollback.

### P1 — Supporting infrastructure: vector stores, RAG, middleware
- **Middleware (already present, to harden)**: PostgreSQL, Redis (rate limiting/key sync patterns), RabbitMQ/worker for async processing — document failure modes, retries, DLQ strategy, and backpressure.
- **Vector stores & RAG**: introduce a deliberate retrieval path (indexing pipeline, chunking policy, embedding strategy, evaluation) only when a use case requires it; treat retrieval quality as a product metric.
- **Data flows**: define contracts between services and any future agent/orchestrator layer; version APIs and event schemas.

### P2 — Experimentation & ecosystem adoption (continuous)
- Continuously evaluate agent frameworks/patterns (e.g. LangChain/LangGraph or equivalent) against the platform’s needs; prefer small spikes with clear exit criteria.
- Track model/tooling changes; maintain an “adopt, adapt, or avoid” log for production decisions.

### P2 — Performance, capacity, and load discipline
- **Performance**: profiling and root-cause analysis for hot paths (`gateway-service`, `api-service`, DB queries, Redis). Document budgets (p50/p95/p99).
- **Capacity & resource management**: right-size requests/limits, plan HPA strategy where applicable, and define cluster/node scaling assumptions (single-node k3s today → path to multi-node if needed).
- **Stress/load testing**: repeatable load tests (scenarios for auth, key validation, chat completions), identify bottlenecks (DB connections, Redis, upstream model latency), remove redundant work.
- **Reliability/availability**: reduce single points of failure where feasible, improve rollback and rollout practices (beyond manual `kubectl rollout undo`).

### P2 — Automated technical operations platform
- Automate repetitive ops: environment validation, deployment verification, secret rotation runbooks (documented), backup/restore checks, and scheduled health reports.
- Once reliable, replace toil with agent workflows (triage → propose fix → human approval → execute → verify) for NAT/DNS repair, deployment verification, and capacity reports.
- Prefer GitOps/automation gates over manual apply for production changes; keep audit trails.

### Ongoing — Troubleshooting playbook (cross-layer)
- Standard paths for issues across **application → middleware (Postgres/Redis/RabbitMQ) → Kubernetes/network (Traefik, NAT/DNS) → AWS infra (SSM, routes, SGs)**, with checklists linked from `docs/jaringan.md`, `docs/akses-kubectl.md`, and service logs.
- Record each production issue as a reusable runbook plus an evaluation case for future agent-assisted operations.

## Getting Started

### 1. Prerequisites

- AWS account with billing enabled and permissions to create VPC, EC2, and IAM resources.
- Terraform, AWS CLI, `kubectl`, Docker, and Node.js 22+ installed.
- AWS Session Manager plugin installed for SSM port forwarding.
- A domain whose DNS you control (this project uses `tokenaiku.my.id`).
- Optional: a Cloudflare account with a tunnel token if you want to use the outbound-only tunnel instead of the NAT path.
- A Docker Hub account, or update the image names in `clusters/apps/` and `kubernetes_manual/` to your own registry.

### 2. Set Up Infrastructure

Create `terraform/terraform.tfvars` (not committed) with your own values:

```hcl
aws_region      = "ap-southeast-3"
public_ip_local = "YOUR_PUBLIC_IP/32"
key_name        = "YOUR_KEY_PAIR"
instance_type   = "t3.small"
```

Then provision the infrastructure:

```bash
cd terraform
terraform init
terraform apply
```

Terraform outputs the VPC, subnet, instance IDs, private IPs, and security group IDs.

### 3. Deploy the Application

Access the k3s API through SSM port forwarding first. The full walkthrough is in [`docs/akses-kubectl.md`](./docs/akses-kubectl.md).

```bash
aws ssm start-session --region ap-southeast-3 \
  --target <appserver-instance-id> \
  --document-name AWS-StartPortForwardingSession \
  --parameters '{"portNumber":["6443"],"localPortNumber":["6443"]}'
```

In another terminal:

```bash
export KUBECONFIG=~/.kube/config-microservice
kubectl apply -f kubernetes_manual/namespace.yml
```

Create the required Secrets manually with your own values. Do not commit real credentials; the placeholder secret manifests in `kubernetes_manual/` are tracked today and should be rotated and migrated to an encrypted secret manager (see the P0 roadmap):

```bash
kubectl -n microservice-app create secret generic postgres-secret \
  --from-literal=POSTGRES_USER=postgres \
  --from-literal=POSTGRES_PASSWORD='change-me' \
  --from-literal=POSTGRES_DB=saasdb

kubectl -n microservice-app create secret generic apiservice-secret \
  --from-literal=JWT_SECRET='change-me' \
  --from-literal=POSTGRES_USER=postgres \
  --from-literal=POSTGRES_PASSWORD='change-me' \
  --from-literal=POSTGRES_DB=saasdb \
  --from-file=tls.crt=./tls.crt \
  --from-file=tls.key=./tls.key

kubectl -n microservice-app create secret generic gatewayservice-secret \
  --from-literal=RABBITMQ_DEFAULT_USER=guest \
  --from-literal=RABBITMQ_DEFAULT_PASS=guest
```

> The ingress references `tls.crt` and `tls.key` in `apiservice-secret`, and the certificate must be valid for `tokenaiku.my.id`. A self-signed pair works for the origin but browsers will warn. To generate one:
>
> ```bash
> openssl req -x509 -nodes -newkey rsa:2048 -days 365 \
>   -keyout tls.key -out tls.crt \
>   -subj "/CN=tokenaiku.my.id" \
>   -addext "subjectAltName=DNS:tokenaiku.my.id,DNS:www.tokenaiku.my.id"
> ```
>
> For a warning-free setup, replace it with a Let's Encrypt (certbot) or Cloudflare Origin certificate for the same hostname.

Deploy the workloads:

```bash
kubectl apply -f kubernetes_manual/database
kubectl apply -f kubernetes_manual/redis
# RabbitMQ/worker are optional and currently disabled under kubernetes_manual/_disabled/
kubectl apply -f clusters/apps/api-service
kubectl apply -f clusters/apps/gateway-service
kubectl apply -f clusters/apps/frontend
kubectl apply -f clusters/infrastructure/ingress
```

Check the result:

```bash
kubectl -n microservice-app get pods,svc,ingress
kubectl -n microservice-app rollout status deployment/apiservice-deployment
```

On first run, apply the Prisma migrations in `apps/api-service/prisma/migrations` against PostgreSQL (for example with `npx prisma migrate deploy` from a machine that can reach the database).

`worker-service` is implemented under `apps/worker-service` but does not have a Kubernetes manifest yet. It and RabbitMQ are optional on the 2 GB node.

### 4. Expose the Application (DNS + NAT, or Cloudflare Tunnel)

#### Primary: DNS to the NAT Elastic IP

```bash
terraform -chdir=terraform output
```

Create an `A` record for `tokenaiku.my.id` pointing at the NAT Elastic IP (for this deployment `15.232.223.13`). The NAT instance already forwards `:80`/`:443` to the appserver, so no extra port-forwarding is needed. Verify:

```bash
curl -I http://tokenaiku.my.id          # 308 -> https://tokenaiku.my.id/
curl -kI https://tokenaiku.my.id        # 200 from nginx (self-signed cert)
curl -k https://tokenaiku.my.id/v1/chat/completions \
  -H 'Content-Type: application/json' \
  -d '{"messages":[{"role":"user","content":"hi"}]}'   # {"error":"API key required ..."}
```

If a DNAT rule needs to be repaired on a running NAT instance (for example after the instance is replaced), connect with `aws ssm start-session --target <nat-instance-id>` and run the idempotent script in [`docs/jaringan.md`](docs/jaringan.md#45-skrip-penerapan-idempoten).

#### Optional: Cloudflare Tunnel

The tunnel gives an outbound-only path and manages public TLS at Cloudflare's edge. It is not required for the DNS + NAT path above. To enable it:

1. Create a tunnel in Cloudflare Zero Trust and store the token as a Secret:

   ```bash
   kubectl apply -f kubernetes_manual/cloudflare-tunnel/namespace.yaml

   kubectl -n cloudflare-tunnel create secret generic cloudflare-tunnel-token \
     --from-literal=token='PASTE_TOKEN_HERE'
   ```

2. Set `replicas: 1` in `kubernetes_manual/cloudflare-tunnel/deployment.yaml` and apply it:

   ```bash
   kubectl apply -f kubernetes_manual/cloudflare-tunnel/deployment.yaml
   ```

3. In the Cloudflare dashboard, add a public hostname:

   | Field | Value |
   |---|---|
   | Hostname | `tokenaiku.my.id` |
   | Service | `https://traefik.kube-system.svc.cluster.local:443` |
   | TLS → No TLS Verify | On |
   | SSL/TLS mode | Full |

4. If both paths are enabled, either point DNS at the tunnel (Cloudflare-proxied `CNAME`) or keep the `A` record to the Elastic IP — do not rely on both at once.

The tunnel overview and diagrams are in [`docs/arsitektur.md`](./docs/arsitektur.md). The `cloudflared` Deployment itself is in `kubernetes_manual/cloudflare-tunnel/`.

### 5. Run Locally with Docker Compose

For local development, the whole stack can run without Kubernetes:

```bash
docker compose up --build
```

Create the `.env` files under `apps/` first (use the provided `.env.example` files where available).

| Service | URL |
|---|---|
| Frontend | http://localhost:3000 |
| API service | http://localhost:4000 |
| Gateway service | http://localhost:5000 |
| RabbitMQ management | http://localhost:15672 |

### 6. Monitoring

The monitoring EC2 instance is created by Terraform and has no public IP. Connect to it through SSM Session Manager. Prometheus and Grafana can be installed on this host when needed.

## Documentation

- [`docs/arsitektur.md`](./docs/arsitektur.md) — infrastructure, ingress, and Cloudflare Tunnel diagrams.
- [`docs/jaringan.md`](./docs/jaringan.md) — VPC, route tables, security groups, NAT/iptables, node DNS, and Kubernetes (CoreDNS) DNS.
- [`docs/akses-kubectl.md`](./docs/akses-kubectl.md) — kubectl access from a laptop through SSM.
- [`docs/cicd-api-service.md`](./docs/cicd-api-service.md) — CI/CD walkthrough for the API service (note: some deploy/coverage sections describe intended behavior not yet implemented).
- [`docs/panduan-sonarqube.md`](./docs/panduan-sonarqube.md) — SonarQube setup and usage.
