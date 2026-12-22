# ADR-0002: Single-node k3s di EC2 sebagai pengganti EKS

- Status: Diterima
- Tanggal: 2026-12-22
- Konteks terkait: `README.md`, `docs/arsitektur.md`, `docs/jaringan.md`, `infra/aws/variables.tf`

## Konteks

Aplikasi terdiri dari empat service Node.js (`frontend-service`, `api-service`,
`gateway-service`, `worker-service`) ditambah PostgreSQL, Redis, dan RabbitMQ.
Delivery memakai manifest Kubernetes dan Flux GitOps, dengan Traefik sebagai
ingress. Infrastruktur berjalan di satu akun AWS pribadi dan harus muat di satu
node kecil dengan biaya tetap rendah.

Kebutuhan teknis Kubernetes yang dipakai mencakup Deployment, StatefulSet,
Service, Ingress, ConfigMap, Secret, PVC, probe, serta resource request/limit.

## Keputusan

Menjalankan k3s sebagai control plane sekaligus worker pada satu EC2 `t3.small`
(2 vCPU / 2 GB) di private subnet. Traefik memakai ingress bawaan k3s, dan
penyimpanan stateful memakai volume lokal node.

## Konsekuensi

### Positif

- Tidak ada biaya managed control plane seperti di EKS.
- Instalasi dan operasi lebih ringan: satu binary k3s, ingress Traefik sudah
  termasuk, dan cluster cukup dijalankan di satu node.
- Cukup untuk menjalankan empat service dan data layer pada skala project
  personal, selama resource dibatasi dengan ketat.
- Kontrol penuh atas versi Kubernetes, konfigurasi, dan penyimpanan.

### Negatif / risiko

- Tidak ada high availability. Control plane dan seluruh workload berada di satu
  node, jadi node mati berarti seluruh layanan ikut mati.
- Upgrade Kubernetes, patch OS, sertifikat, dan backup `etcd` menjadi tanggung
  jawab sendiri.
- Kapasitas 2 GB terbatas. Monitoring dipisahkan ke host private terpisah,
  Alloy dibatasi CPU/memori, dan worker RabbitMQ di-scale ke nol saat idle agar
  node tidak kehabisan resource.
- Untuk skenario produksi dengan SLA lebih tinggi, single-node bukan pilihan
  yang tepat.

## Alternatif yang dipertimbangkan

- **EKS**: control plane dikelola AWS dan lebih siap untuk high availability,
  tetapi ada biaya tetap control plane per cluster ditambah worker node dan
  komponen pendukung. Untuk satu node kecil, biaya tetapnya terlalu besar.
- **kubeadm di EC2**: kontrol lebih manual dan beban operasional lebih tinggi
  dibanding k3s tanpa manfaat yang sebanding untuk skala ini.

## Tindak lanjut

- Dokumentasikan dan uji prosedur backup `etcd`/snapshot k3s serta restore.
- Jika kebutuhan ketersediaan meningkat, evaluasi multi-node k3s atau EKS dengan
  perbandingan biaya dan kompleksitas operasional yang baru.
