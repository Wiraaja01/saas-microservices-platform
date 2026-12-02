# LGTM Monitoring Stack (Docker Compose)

Four-container observability stack for the monitoring EC2 host:

| Component | Image | Role | Port(s) |
|---|---|---|---|
| **Loki** | `grafana/loki:3.6.23` | Log storage/query (LogQL) | `3100` |
| **Grafana** | `grafana/grafana:13.3.2` | Visualization, datasource provisioning | `127.0.0.1:3000` |
| **Tempo** | `grafana/tempo:2.8.4` | Distributed tracing (OTLP) | `4317` (gRPC), `4318` (HTTP), `127.0.0.1:3200` |
| **Mimir** | `grafana/mimir:3.2.7` | Metrics storage (Prometheus remote write / PromQL) | `9009` |

Data flow:

```
apps / Alloy ──logs──▶ Loki ───────────┐
apps / Alloy ──OTLP──▶ Tempo ──metrics─▶ Mimir
apps / Alloy ──remote_write──────────▶ Mimir
                                        └──▶ Grafana (all three datasources)
```

`prometheus` (Mimir) is the default Grafana datasource. Tempo's `metrics_generator` remote-writes service-graph and span metrics into Mimir, so trace-derived metrics are queryable without an extra Prometheus.

## Files

```
monitoring/
├── docker-compose.yml
├── .env.example
├── grafana/provisioning/datasources/datasources.yaml
├── loki/loki-config.yaml
├── mimir/mimir-config.yaml
└── tempo/tempo-config.yaml
```

All backends use local filesystem storage in Docker volumes and single-binary mode — this is a single-host setup, not HA.

## Quick start

On the monitoring host (Ubuntu, Docker + Compose installed):

```bash
cd monitoring
cp .env.example .env          # set a strong GF_SECURITY_ADMIN_PASSWORD
docker compose up -d
docker compose ps
```

Check readiness (takes ~15-30 s on first start):

```bash
curl -s localhost:3100/ready   # loki
curl -s localhost:3200/ready   # tempo
curl -s localhost:9009/ready   # mimir
curl -s localhost:3000/api/health
```

Logs and lifecycle:

```bash
docker compose logs -f --tail=100 mimir
docker compose restart grafana
docker compose down            # keep volumes
docker compose down -v         # delete all observability data
```

## Accessing Grafana

Grafana listens on `127.0.0.1:3000` only. From a laptop with the AWS Session Manager plugin:

```bash
aws ssm start-session \
  --target "$(terraform -chdir=terraform output -raw monitoring_instance_id)" \
  --document-name AWS-StartPortForwardingSession \
  --parameters '{"portNumber":["3000"],"localPortNumber":["3000"]}'
```

Then open <http://localhost:3000>. Loki/Tempo/Mimir are queried through Grafana; no need to expose them to your laptop.

## Network / security group

The instance is in the private subnet and is reached through SSM, so **no SSH or public ingress is required**. The appserver (and any collector) must reach the ingest ports, so add inbound rules on `aws_sg_monitoring` from the private subnet CIDR (or the appserver security group):

| Port | Protocol | Source | Purpose |
|---|---|---|---|
| `3100` | TCP | private subnet | Loki push/query |
| `4317` | TCP | private subnet | Tempo OTLP gRPC |
| `4318` | TCP | private subnet | Tempo OTLP HTTP |
| `9009` | TCP | private subnet | Mimir remote write/query |

The current Terraform security group has no ingress rules at all, so these must be added before apps can ship telemetry. Do not expose `3100`/`4317`/`4318`/`9009` to `0.0.0.0/0`.

## Capacity: does this fit a t3.small?

The monitoring host is a **t3.small: 2 vCPU, ~1.9 GiB RAM, no swap, 8 GiB gp2 root volume**.

**Verdict: it boots and works, but it is at the edge — not comfortable.**

Measured/computed numbers:

- Container memory limits: **1,408 MiB total** (Grafana 384 + Loki 288 + Tempo 288 + Mimir 448), leaving roughly **300 MiB** for Ubuntu, Docker, and page cache out of 1.9 GiB.
- Idle usage during a local smoke test: Grafana ~305 MiB, Loki ~30 MiB, Tempo ~27 MiB, Mimir ~38 MiB. Queries and dashboard rendering push Grafana up, which is why its limit is the largest.
- Images total **~600 MiB compressed, ~1.2 GiB uncompressed**. Only **~4.3 GiB** is free on the 8 GiB volume, and Loki/Tempo/Mimir write data continuously.
- Retentions are reduced for this host: Loki **7 days**, Mimir **7 days**, Tempo **72 hours**.
- t3.small is burstable: 2 vCPU with a 20%/vCPU baseline (≈40% total). Sustained ingestion plus queries can drain CPU credits.

### Recommended for this VM

1. **Add swap** (2 GiB) so a Grafana query spike degrades instead of OOM-killing a backend:

   ```bash
   sudo fallocate -l 2G /swapfile
   sudo chmod 600 /swapfile
   sudo mkswap /swapfile
   sudo swapon /swapfile
   echo '/swapfile none swap sw 0 0' | sudo tee -a /etc/fstab
   sudo sysctl -w vm.swappiness=10
   ```

2. **Grow the root volume to at least 30 GiB** (gp3 is cheaper/faster than the current 8 GiB gp2, which has only 100 IOPS baseline). After resizing the EBS volume in AWS:

   ```bash
   sudo growpart /dev/nvme0n1 1
   sudo resize2fs /dev/nvme0n1p1
   df -h /
   ```

3. If the stack is expected to be always-on with real traffic, **move to t3.medium (4 GiB)**. On t3.small, keep log/metric ingestion low (Loki is capped at 2 MB/s) and query dashboards sparingly.

## Retention and disk growth

Adjust in the config files, then `docker compose up -d` to recreate:

- `loki/loki-config.yaml` → `limits_config.retention_period: 168h`
- `mimir/mimir-config.yaml` → `limits.compactor_blocks_retention_period: 168h`
- `tempo/tempo-config.yaml` → `compactor.compaction.block_retention: 72h`

Sizing rule of thumb: at a few GB/day of logs+traces, 7-day retention on a 30 GiB disk is safe; on the current 8 GiB disk it will fill quickly. Monitor with `df -h /` and `docker system df`.

## What is not included yet

- **No collector/shipper.** Apps still need Prometheus scraping or a remote-write client, and log/trace shipping (Grafana Alloy or Promtail/OTel Collector) must be added on the cluster side.
- **No dashboards or alert rules** provisioned yet — only datasources.
- **No TLS/auth** on Loki/Tempo/Mimir; safe only because they are private-subnet-only.
- **No HA/backups.** Single instance, local volumes; losing the instance loses observability history.
- Loki is single-tenant (`auth_enabled: false`), Mimir single-tenant (`multitenancy_enabled: false`).

## Validation done

- Loki `-verify-config`, Tempo `-config.verify`, and Mimir startup checked against the pinned image versions.
- Full stack started locally with the same compose file: all four containers healthy, Grafana provisioning loaded all three datasources, Grafana datasource health checks passed, and a Loki push/query plus a Tempo OTLP trace ingest/read succeeded.
