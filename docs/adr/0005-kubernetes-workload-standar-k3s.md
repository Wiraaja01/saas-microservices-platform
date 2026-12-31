# ADR-0005: Standar workload Kubernetes hemat resource di k3s node 2 GB

- Status: Diterima
- Tanggal: 2026-12-31
- Konteks terkait: `clusters_GitOps/apps/`, `clusters_GitOps/infrastructure/`, `clusters_GitOps/dev-clust/argocd/values-argocd.yaml`, `README.md`

## Konteks

Cluster k3s berjalan pada satu EC2 `t3.small` (2 vCPU / 2 GB) di private subnet
(lihat ADR-0002). Di node yang sama berjalan empat service aplikasi, PostgreSQL,
Redis, Argo CD, Traefik, Alloy, dan komponen sistem. Kapasitas RAM sangat
terbatas; pernah terjadi `CrashLoopBackOff` karena memory limit dan liveness
probe yang terlalu agresif.

Manifest perlu konsisten, bisa direview di Git, tidak menimpa perubahan manual,
dan tidak membuat node OOM. Ketersediaan tinggi bukan target saat ini karena
memang hanya ada satu node.

## Keputusan

Standar workload di cluster:

- **Struktur manifest.** Semua resource aplikasi dan infrastruktur berada di
  namespace `microservice-app` (Alloy di `monitoring`), dikelola Argo CD
  ApplicationSet dari folder `clusters_GitOps/`. Tiap service/komponen memakai
  folder Kustomize sendiri (`kustomization.yaml`). File `*-secret.yaml`
  di-ignore dan tidak dicantumkan di kustomization; secret dibuat manual di
  luar Git sampai ada solusi sealed/encrypted secret.
- **Stateless service.** Memakai Deployment `replicas: 1` (worker `replicas: 0`
  selama RabbitMQ nonaktif). `api-service` memakai startup, readiness, dan
  liveness probe HTTP `/health` (startup tolerance 30 × 5s = 150s), serta
  resource request/limit. Service HTTP lain wajib mengikuti pola yang sama.
- **Resource request/limit ketat.** Contoh: api-service `500m/128Mi` request,
  `500m/256Mi` limit; frontend `50m/32Mi` → `200m/64Mi`; gateway `100m/128Mi` →
  `300m/256Mi`; worker `100m/128Mi` → `500m/256Mi`; cloudflared `10m/32Mi` →
  `100m/128Mi`. Semua container dibatasi agar satu workload tidak menghabiskan
  node.
- **Data layer.** PostgreSQL memakai StatefulSet 1 replica dengan PVC 1Gi,
  StorageClass `rancher.io.local-path` (`reclaimPolicy: Retain`,
  `volumeBindingMode: WaitForFirstConsumer`), dan probe `pg_isready`. Redis
  memakai Deployment dengan strategy `Recreate`, `maxmemory 40mb` +
  `allkeys-lru`, tanpa persistence, dan `automountServiceAccountToken: false`.
- **Hemat RAM secara eksplisit.** RabbitMQ belum dimasukkan ke kustomization
  infrastructure dan worker di-scale ke nol. Keduanya baru diaktifkan bersamaan
  setelah budget RAM cukup.
- **Ingress.** Traefik bawaan k3s dipakai sebagai ingress; Cloudflare Tunnel
  (cloudflared `replicas: 0` saat tidak dipakai) disediakan sebagai jalur masuk
  alternatif tanpa public IP.

## Konsekuensi

### Positif

- Beban kerja muat di node 2 GB; request membantu scheduler, limit mencegah satu
  container menghabiskan memori node.
- Probe membedakan pod yang belum siap, hang, dan butuh waktu inisialisasi;
  `startupProbe` mencegah liveness membunuh aplikasi yang masih start.
- Data PostgreSQL bertahan saat pod dihapus karena PVC `Retain`, sementara
  Redis dibatasi dan dianggap cache yang boleh hilang.
- Manifest deklaratif, terisolasi per folder Kustomize, dan otomatis
  dikembalikan Argo CD jika ada perubahan manual (`selfHeal`).

### Negatif / risiko

- Tidak ada HA: semua workload single replica di satu node. Restart pod atau
  node mati berarti downtime.
- PVC `local-path` terikat pada node. Kehilangan node/disk berarti kehilangan
  data kecuali ada backup; tidak ada snapshot otomatis.
- Limit memori yang terlalu ketat bisa memicu `OOMKilled` (exit 137); limit CPU
  menyebabkan throttling. Tuning berdasarkan metrik belum optimal karena metrik
  belum di-scrape ke Mimir.
- Beberapa workload belum lengkap: gateway, frontend, worker, dan sebagian
  service lain belum punya probe HTTP; image masih ada yang memakai tag
  `v2`/`latest` dengan `imagePullPolicy: Always`/`IfNotPresent`.
- Secret harus dibuat manual setelah namespace dibuat; kalau terlewat, pod
  gagal dengan `CreateContainerConfigError`.
- Fitur async (RabbitMQ + worker) belum berjalan karena dimatikan untuk hemat
  RAM.

## Alternatif yang dipertimbangkan

- **Helm chart per service**: lebih kuat untuk templating dan multi-environment,
  tetapi menambah lapisan abstraksi untuk empat service kecil; Kustomize per
  folder sudah cukup.
- **Multi-replica / HA / managed database**: meningkatkan keandalan, tetapi
  tidak muat di 2 GB dan menambah biaya (RDS, EBS multi-AZ). Ditunda sampai
  kebutuhan SLA naik.
- **Mengaktifkan RabbitMQ dan worker sekarang**: membuat alur lengkap, tetapi
  berisiko OOM di node 2 GB. Dipilih menonaktifkan sementara.
- **hostPath langsung untuk PostgreSQL**: lebih sederhana, tetapi kurang
  portabel dan rawan salah mount dibanding PVC dengan StorageClass.

## Tindak lanjut

- Lengkapi probe dan resource request/limit untuk gateway, frontend, worker,
  serta semua service data.
- Migrasikan image ke tag immutable `:sha`/digest dan `imagePullPolicy:
  IfNotPresent`; sinkronkan dengan keluaran CI.
- Uji backup dan restore PostgreSQL serta snapshot cluster secara berkala.
- Pertimbangkan Sealed Secrets/SOPS/External Secrets agar secret bisa dikelola
  GitOps tanpa commit plaintext.
- Tambahkan NetworkPolicy, Pod Security, dan pengecekan `OOMKilled` di
  monitoring; aktifkan RabbitMQ + worker saat RAM sudah cukup.
