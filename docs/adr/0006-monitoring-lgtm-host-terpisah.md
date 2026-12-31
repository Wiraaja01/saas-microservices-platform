# ADR-0006: LGTM di host terpisah dengan Grafana Alloy DaemonSet

- Status: Diterima
- Tanggal: 2026-12-31
- Konteks terkait: `monitoring/docker-compose.yml`, `monitoring/loki/loki-config.yaml`, `monitoring/tempo/tempo-config.yaml`, `monitoring/mimir/mimir-config.yaml`, `clusters_GitOps/monitoring/alloy/`, `monitoring/grafana/provisioning/datasources/datasources.yaml`

## Konteks

Aplikasi berjalan di k3s single-node dengan 2 vCPU / 2 GB (lihat ADR-0002).
Node tersebut sudah menjalankan empat service, data layer, Argo CD, Traefik, dan
komponen sistem. Menjalankan Grafana, Loki, Tempo, dan Mimir (LGTM) di dalam
node yang sama berisiko menghabiskan RAM dan mengganggu aplikasi.

Observability yang dibutuhkan: log terpusat, trace, metrik, serta UI Grafana
yang bisa menghubungkan ketiganya dan tidak terbuka ke internet. Backend juga
sebaiknya tetap hidup ketika cluster di-rebuild/di-reset, dan solusinya harus
cukup ringan untuk dipelajari serta dioperasikan sendiri.

## Keputusan

- **Backend LGTM di host terpisah.** Grafana, Loki, Tempo, dan Mimir berjalan
  di host monitoring pada private subnet melalui Docker Compose dengan volume
  persisten dan batas resource: Grafana `512m` (GOMEMLIMIT `480MiB`), Loki
  `288m` (`250MiB`), Tempo `288m` (`250MiB`), Mimir `448m` (`400MiB`).
  Grafana hanya listen di `127.0.0.1:3000`; akses UI lewat Cloudflare Tunnel +
  Cloudflare Access, tanpa port monitoring dibuka ke publik.
- **Penyimpanan lokal, single-tenant, retensi pendek.** Loki memakai filesystem
  TSDB (`retention_period: 168h`), Tempo blocks lokal (`block_retention: 72h`),
  Mimir blocks filesystem (`compactor_blocks_retention_period: 168h`).
  Replication factor 1 dan `auth_enabled: false`/`multitenancy_enabled: false`
  karena hanya bagi internal host privat. Data telemetri dianggap operasional
  dan boleh hilang, bukan sumber kebenaran.
- **Datasource Grafana di-provisioning.** Mimir sebagai Prometheus default,
  Loki, dan Tempo dengan korelasi trace → log (trace/span ID, rentang waktu
  ±5 menit), trace → metrics, service map, dan node graph.
- **Collector Alloy sebagai DaemonSet.** Alloy berjalan di namespace
  `monitoring` di setiap node dengan tolerations `Exists`. Alloy:
  - menemukan pod lewat `discovery.kubernetes` dan mengirim log via
    `loki.source.kubernetes` ke Loki;
  - menerima OTLP gRPC/HTTP (`4317`/`4318`) dan meneruskan trace ke Tempo;
  - memakai ServiceAccount/ClusterRole read-only (nodes, pods, pods/log,
    services, endpoints, endpointslices, `/metrics`);
  - dibatasi `30m/32Mi` request, `150m/96Mi` limit, `GOMEMLIMIT=80MiB`, dengan
    hostPath `/var/log` dan `/var/lib/alloy` untuk data sementara.
- **Akses dan jaringan.** Backend hanya menerima koneksi dari jaringan privat;
  Grafana diekspos melalui Cloudflare Tunnel + Access.

## Konsekuensi

### Positif

- RAM node k3s tetap lega: Alloy dibatasi 96Mi, sedangkan LGTM penuh tidak
  perlu berbagi RAM dengan aplikasi.
- Telemetri dan riwayat tetap ada saat cluster di-rebuild; satu backend bisa
  melayani cluster tambahan.
- Docker Compose sederhana, murah, dan transparan; `mem_limit` + `GOMEMLIMIT`
  mengurangi risiko OOM host.
- Korelasi log–trace–metric lewat provisioning datasource memudahkan
  troubleshooting dari satu UI; Alloy tidak vendor-lock dan siap untuk mode
  multi-node.

### Negatif / risiko

- Single host dan single replica: jika host monitoring mati, observability ikut
  mati justru saat insiden; data lokal hilang jika disk rusak.
- **Metrik belum terisi.** Config Alloy saat ini hanya logs + traces, belum ada
  `prometheus.scrape`/remote write ke Mimir, sehingga datasource Mimir kosong.
- **Trace belum terisi** sampai aplikasi diinstrumentasi OpenTelemetry dan
  mengirim OTLP ke Alloy.
- `loki.source.kubernetes` membaca log lewat API server. Di multi-node,
  DaemonSet tanpa filter node bisa membuat log dobel dan membebani API server.
- Retensi pendek (7 hari untuk log/metrik, 72 jam untuk trace), tanpa autentikasi
  antar-komponen dan tanpa alerting terkonfigurasi.
- Upgrade Docker Compose manual dan di luar GitOps, sehingga rawan drift.
- Akses Grafana bergantung pada Cloudflare Tunnel/Access.

## Alternatif yang dipertimbangkan

- **LGTM in-cluster via Helm (jalur B)**: lebih portabel dan dikelola Argo CD,
  tetapi total kebutuhan RAM besar untuk node 2 GB; cocok untuk lab terpisah
  atau cluster ≥ 8 GB.
- **Managed observability** (CloudWatch, Grafana Cloud, Datadog): mengurangi
  beban operasi dan memberi HA, tetapi berbiaya berdasarkan volume/retensi dan
  data keluar dari jaringan privat. Dipertimbangkan jika kebutuhan naik.
- **Prometheus + ELK/EFK**: matang, tetapi lebih berat dan kompleks; LGTM
  sudah mendukung log, trace, dan metrik dengan korelasi yang baik.
- **Agent langsung di host node**: lebih sedikit komponen di cluster, tetapi
  tidak otomatis menemukan pod dan tidak mengikuti penjadwalan workload.

## Tindak lanjut

- Tambahkan scraping metrik di Alloy: kubelet/cAdvisor, kube-state-metrics,
  CoreDNS `:9153`, dan endpoint `/metrics` aplikasi, lalu remote write ke
  Mimir.
- Instrumentasi keempat service dengan OpenTelemetry SDK (OTLP ke Alloy) dan
  sertakan `trace_id` di log.
- Konfigurasi alert rule + contact point di Grafana dan uji lewat game day.
- Filter node pada DaemonSet jika cluster menjadi multi-node, atau ubah sumber
  log ke file; pertimbangkan `loki.source.file` untuk mengurangi beban API.
- Backup volume Grafana/config dan rencana retensi; evaluasi in-cluster LGTM
  atau managed service jika node diperbesar atau kebutuhan HA muncul.
- Hardening: aktifkan auth/TLS antar-komponen, batasi akses jaringan backend,
  pertimbangkan menjalankan Alloy sebagai non-root.
