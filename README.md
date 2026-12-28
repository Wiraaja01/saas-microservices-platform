# Microservice on Kubernetes with CI/CD

A personal DevOps project: an AI API gateway platform running on a single-node k3s cluster on AWS. Infrastructure is provisioned with Terraform, applications are delivered with Argo CD after GitHub Actions builds and scans them, and observability runs as a lean LGTM stack behind Cloudflare Access.

## Project Overview

![Tampilan Depan Website](./asset/image/Frontend-App.png)

- **Infrastructure as Code:** Terraform provisions a VPC `10.30.0.0/16` with a public subnet (NAT instance) and a private subnet (appserver + monitoring host). The instances have no public IP and are reachable only through AWS SSM for security measuring.

- **Application:** Four Node.js services plus a data layer.
  - `frontend-service` — React + Vite dashboard served by nginx.
  - `api-service` — Express + Prisma API for JWT auth, API keys, and analytics.
  - `gateway-service` — OpenAI-compatible `/v1/chat/completions` with API-key validation and Redis rate limiting.
  - `worker-service` — RabbitMQ consumer that persists request logs.
  - PostgreSQL (StatefulSet + PVC), Redis, and RabbitMQ.

- **Delivery:** Argo CD reconciles the Kubernetes manifests from `clusters_GitOps/infrastructure`, `clusters_GitOps/apps`, and `clusters_GitOps/monitoring`. Traefik (bundled with k3s) terminates TLS and routes `/`, `/api`, and `/v1`. Docker images are built and pushed by CI; Argo CD syncs the desired state from Git.

- **CI/CD:** GitHub Actions with one reusable workflow. Tests, SonarQube SAST, and (for API/Gateway) Trivy image scanning run before images are pushed to Docker Hub.

- **Security:** Private subnets, no SSH or Kubernetes API inbound rules, SSM Session Manager for admin access, Kubernetes Secrets for credentials, API-key auth, and rate limiting. Grafana is additionally protected by Cloudflare Access.

- **Monitoring:** A private monitoring host runs Grafana, Loki, Tempo, and Mimir via Docker Compose. Alloy runs as a DaemonSet on k3s, tails pod logs into Loki, and exposes an OTLP endpoint for traces.

## Architecture

![System architecture](./asset/image/System-Architecture.png)

Public traffic resolves `tokenaiku.my.id` to the NAT Elastic IP. The NAT instance DNATs TCP `:80`/`:443` to the private appserver, where Traefik routes requests to the services:

| Path | Backend |
|---|---|
| `/` | `frontend-service:80` |
| `/api` | `apiservice-service:4000` |
| `/v1` | `gatewayservice-service:5000` |

### On-prem plan

![On-prem architecture](./asset/image/On-Prem-Architecture.png)

The same stack (k3s, Traefik, Argo CD, LGTM) moves to a self-hosted server. Ingress
stays outbound-only through Cloudflare Tunnel, so no public IP, NAT/DNAT, or
port forwarding is required. `infra/onprem/terraform` provisions the k3s VM on
libvirt/KVM with cloud-init (Ubuntu Noble, storage pool `default`, qcow2
copy-on-write); see [`infra/onprem/terraform/README.md`](./infra/onprem/terraform/README.md).

## CI/CD Pipeline

![CI/CD pipeline](./asset/image/CICD-Pipeline.png)

- Workflows live in `.github/workflows/`; `ci-template.yaml` is reusable and called per service.
- Triggers are path-filtered pushes and pull requests to `main`.
- Stages: build and test → SonarQube → Trivy (API/Gateway only) → push `:sha` and `:latest` to Docker Hub.
- Deployment is GitOps: after the image is pushed, update the tag in Git and let Argo CD sync. Rollback is a revert of the manifest commit.

```bash
kubectl -n argocd get applications
kubectl -n microservice-app rollout status deployment/<name>
```

## Monitoring

![Monitoring stack](./asset/image/Monitoring-Stack.png)

- **Backend:** `monitoring/` runs Grafana, Loki (logs), Tempo (traces), and Mimir (metrics) with Docker Compose on the private monitoring host.
- **Collection:** Alloy runs as a DaemonSet on k3s. It reads pod logs and forwards them to Loki, and listens on OTLP `4317`/`4318` for traces.
- **Access:** Grafana is exposed at `https://grafana.tokenaiku.my.id` through a Cloudflare Tunnel and an Access policy. No monitoring port is opened to the internet.
- **Traces and metrics** stay empty until the applications are instrumented with an OpenTelemetry SDK. Logs work out of the box.

## Getting Started

### 1. Prerequisites

- AWS account with permissions for VPC, EC2, and IAM.
- Terraform, AWS CLI, `kubectl`, Docker, and Node.js 22+.
- AWS Session Manager plugin.
- A domain with DNS you control, and a Docker Hub account.

### 2. Provision Infrastructure

Create `terraform/terraform.tfvars`:

```hcl
aws_region      = "ap-southeast-3"
public_ip_local = "YOUR_PUBLIC_IP/32"
key_name        = "YOUR_KEY_PAIR"
instance_type   = "t3.small"
```

```bash
cd terraform
terraform init
terraform apply
```

### 3. Deploy the Application

Access the k3s API through SSM port forwarding (full guide in [`docs/akses-kubectl.md`](./docs/akses-kubectl.md)):

```bash
aws ssm start-session --region ap-southeast-3 \
  --target <appserver-instance-id> \
  --document-name AWS-StartPortForwardingSession \
  --parameters '{"portNumber":["6443"],"localPortNumber":["6443"]}'
```

Argo CD ApplicationSet `microservices` syncs three paths from `main`:

- `clusters_GitOps/infrastructure` — namespace, PostgreSQL, Redis, ingress, Cloudflare Tunnel
- `clusters_GitOps/apps` — frontend, API, gateway, worker
- `clusters_GitOps/monitoring` — Alloy DaemonSet

Manifest Secret (`*-secret.yaml`) sengaja di-ignore dan tidak ikut Git. Setelah
Argo CD membuat namespace `microservice-app`, terapkan secret dari file lokal
yang tidak di-commit (atau buat ulang dengan `kubectl create secret`):

```bash
kubectl apply -f clusters_GitOps/infrastructure/database/postgres-secret.yaml
kubectl apply -f clusters_GitOps/apps/api-service/apiservice-secret.yaml
kubectl apply -f clusters_GitOps/apps/gateway-service/gatewayservice-secret.yaml
kubectl -n argocd get applications
kubectl -n microservice-app get pods,svc,ingress
```


### 4. Deploy the Monitoring Stack

Copy `monitoring/` to the private monitoring host, create `.env` from `.env.example`, and start it:

```bash
sudo docker compose up -d
sudo docker compose ps
```

Alloy is managed by Argo CD. Once it is running, open Grafana and query logs:

```logql
{namespace="microservice-app"}
```

### 5. Run Locally

```bash
docker compose up --build
```

| Service | URL |
|---|---|
| Frontend | http://localhost:3000 |
| API | http://localhost:4000 |
| Gateway | http://localhost:5000 |
| RabbitMQ | http://localhost:15672 |

## Documentation

- [`docs/arsitektur.md`](./docs/arsitektur.md) — infrastructure, ingress, and network diagrams.
- [`docs/jaringan.md`](./docs/jaringan.md) — VPC, security groups, NAT/iptables, and DNS.
- [`docs/akses-kubectl.md`](./docs/akses-kubectl.md) — kubectl access through SSM.
- [`docs/cicd-api-service.md`](./docs/cicd-api-service.md) — pipeline details.

