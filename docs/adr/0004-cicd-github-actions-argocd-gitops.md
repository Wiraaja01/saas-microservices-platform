# ADR-0004: CI di GitHub Actions, CD lewat Argo CD GitOps

- Status: Diterima
- Tanggal: 2026-12-31
- Konteks terkait: `.github/workflows/ci-template.yaml`, `.github/workflows/ci-*.yaml`, `clusters_GitOps/dev-clust/argocd/values-argocd.yaml`, `clusters_GitOps/apps/`, `clusters_GitOps/infrastructure/`

## Konteks

Repository berisi empat service Node.js dalam satu monorepo (`frontend-service`,
`api-service`, `gateway-service`, `worker-service`) dan bersifat publik. Setiap
perubahan perlu melewati test, analisis statis, dan scan image sebelum image
dikirim ke Docker Hub.

Cluster k3s berada di private subnet tanpa public IP. API server `:6443` hanya
bisa dijangkau lewat SSM port forwarding, sehingga GitHub-hosted runner tidak
dapat menjalankan `kubectl` langsung ke cluster. Ada kebutuhan untuk tetap bisa
deploy tanpa membuka API server ke internet dan tanpa menyimpan kubeconfig di
secrets GitHub.

## Keputusan

Memisahkan **CI** dan **CD**:

- **CI di GitHub Actions.** `ci-template.yaml` adalah reusable workflow
  (`workflow_call`) yang dipanggil oleh workflow per service. Tiap workflow
  menggunakan `paths:` filter (folder service + file workflow), `concurrency`
  dengan `cancel-in-progress`, `permissions: contents: read`, dan bisa dipicu
  manual (`workflow_dispatch`). Tahapan: checkout, Node 22 + cache npm,
  `npm ci`, generate Prisma / build / cek sintaks / test sesuai input,
  SonarCloud SAST, build image `:scan`, scan Trivy opsional, lalu push
  `:${GITHUB_SHA}` ke Docker Hub hanya untuk event non-PR. Secrets yang dipakai
  hanya `SONAR_TOKEN_*`, `DOCKERHUB_USERNAME`, dan `DOCKERHUB_TOKEN`.
- **CD lewat Argo CD.** ApplicationSet `microservices` di Argo CD memakai list
  generator untuk tiga path (`clusters_GitOps/infrastructure`,
  `clusters_GitOps/apps`, `clusters_GitOps/monitoring`) dari branch `main`,
  dengan Kustomize per folder, `automated` sync `prune: true`, `selfHeal: true`,
  dan retry. CI tidak pernah memegang kredensial cluster. Perubahan image/tag
  dilakukan di Git, lalu Argo CD yang menyamakan state cluster.
- **Rollback** dilakukan lewat Git (`git revert` commit manifest) atau
  `kubectl rollout undo` / rollback Argo CD saat darurat.

## Konsekuensi

### Positif

- Cluster tetap tertutup: tidak ada port `:6443` yang dibuka ke internet dan
  tidak ada kubeconfig di secrets GitHub.
- Setiap deploy tercatat di riwayat Git, bisa direview, dan drift dikoreksi
  oleh `selfHeal`.
- Logika CI terpusat di satu template; penambahan service cukup membuat workflow
  pemanggil. Path filter, cache npm, dan concurrency menghemat runner.
- Pull request dari fork tidak bisa mendorong image karena step login/push
  dilewati pada event PR.

### Negatif / risiko

- CD bergantung pada kesehatan Argo CD dan branch `main`. Jika Argo CD atau Git
  bermasalah, perubahan tidak sampai ke cluster.
- Promosi tag image ke manifest masih manual; manifest saat ini masih ada yang
  memakai tag `v2`/`latest`, belum konsisten memakai `:${GITHUB_SHA}` yang
  dihasilkan CI.
- Trivy saat ini berjalan dengan `exit-code: 0` (hanya laporan) dan belum aktif
  untuk worker-service; Sonar bisa terlewat jika token kosong; GitHub Actions
  belum dipin ke commit SHA.
- Token Docker Hub dan Sonar adalah secret jangka panjang; belum memakai OIDC
  untuk autentikasi image registry.

## Alternatif yang dipertimbangkan

- **`kubectl` langsung dari GitHub-hosted runner**: runner tidak bisa menjangkau
  API server di private subnet. Membukanya butuh ingress publik dan kubeconfig
  cluster di GitHub, risikonya terlalu tinggi.
- **Self-hosted runner di dalam VPC**: tidak perlu membuka port, tetapi harus
  merawat patcher runner dan mengamankannya karena repo publik.
- **GitHub OIDC → IAM role → `aws ssm send-command`**: tanpa access key statis
  dan tanpa kubeconfig di GitHub, tetapi setup trust policy IAM lebih rumit.
  Cocok sebagai jalur operasi darurat, bukan pipeline utama.
- **Flux sebagai CD**: kemampuan setara, tetapi Argo CD sudah dipakai dan
  dikelola lewat Helm; migrasi tidak memberi manfaat untuk skala ini.

## Tindak lanjut

- Otomatiskan promosi image ke manifest (mis. Argo CD Image Updater atau PR
  bot) dan gunakan tag immutable `:sha` atau digest, bukan `v2`/`latest`.
- Setelah baseline CVE bersih, ubah Trivy menjadi `exit-code: 1` untuk
  CRITICAL/HIGH dan aktifkan untuk semua service.
- Pin GitHub Actions ke commit SHA, lindungi branch `main`, dan batasi siapa
  yang bisa menjalankan `workflow_dispatch`.
- Siapkan runbook darurat via GitHub OIDC + SSM (`aws ssm send-command`) untuk
  kondisi Argo CD down.
- Tambahkan notifikasi kegagalan workflow dan environment approval jika nanti
  ada lingkungan staging/production terpisah.
