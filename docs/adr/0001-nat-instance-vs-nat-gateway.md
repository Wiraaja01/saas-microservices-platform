# ADR-0001: NAT Instance + Elastic IP sebagai pengganti NAT Gateway

- Status: Diterima
- Tanggal: 2026-12-22
- Konteks terkait: `docs/jaringan.md`, `docs/arsitektur.md`, `infra/aws/main.tf`

## Konteks

VPC `10.30.0.0/16` dibagi menjadi public subnet `10.30.1.0/24` dan private
subnet `10.30.10.0/24`. Appserver k3s dan host monitoring berada di private
subnet tanpa public IP. Private subnet tetap butuh akses internet keluar untuk
pull image dan dependensi, sementara akses publik ke aplikasi sempat memakai
DNAT `:80`/`:443` dari NAT ke appserver (sekarang jalur utama memakai
Cloudflare Tunnel dan DNAT menjadi opsional).

Project ini adalah project personal dengan satu cluster dan satu appserver.
Tujuannya menekan biaya tetap tanpa menghilangkan kemampuan outbound dan
kontrol ingress.

## Keputusan

Memakai satu EC2 NAT instance `t3.micro` (Ubuntu 22.04) di public subnet dengan
Elastic IP, `source_dest_check = false`, dan aturan `iptables` untuk MASQUERADE
outbound serta DNAT `:80`/`:443` ke appserver. Route default private subnet
diarahkan ke ENI NAT instance.

## Konsekuensi

### Positif

- Biaya tetap lebih murah dibanding NAT Gateway karena tidak ada biaya per jam
  NAT Gateway dan biaya pemrosesan data per GB.
- NAT instance bisa sekaligus menjadi entry point DNAT untuk port 80/443 saat
  jalur Cloudflare Tunnel tidak dipakai.
- Konfigurasi sepenuhnya bisa dikontrol dan dipelajari, termasuk `iptables`,
  IP forwarding, dan routing.

### Negatif / risiko

- Single point of failure. Kalau instance NAT mati, seluruh akses internet
  private subnet ikut putus.
- Ada beban operasional: patch OS, persistensi `iptables`/`sysctl`, dan
  pengecekan `source_dest_check`.
- Aturan `iptables` dan `user_data` NAT saat ini diatur di luar Terraform
  (`lifecycle.ignore_changes = [ami, user_data]`). Kalau instance di-replace,
  skrip NAT harus dijalankan ulang lewat SSM.
- Security group appserver dan NAT saling terhubung: appserver hanya menerima
  `:80`/`:443` dari security group NAT.

## Alternatif yang dipertimbangkan

- **NAT Gateway**: dikelola AWS, tidak perlu patch OS atau `iptables`, dan bisa
  dibuat per Availability Zone untuk ketersediaan tinggi. Tidak dipilih karena
  biaya tetap dan biaya per GB lebih tinggi untuk satu cluster kecil.
- **Tanpa NAT, hanya VPC endpoint**: cukup untuk SSM, tetapi tidak mencukupi
  kebutuhan outbound umum seperti pull image atau update paket.

## Tindak lanjut

- Jika kebutuhan ketersediaan naik atau beban operasional terlalu besar, evaluasi
  ulang NAT Gateway (managed, bisa multi-AZ) dengan konsekuensi biaya lebih tinggi.
- Pindahkan skrip `iptables` NAT ke `user_data` Terraform atau Ansible agar
  rekonstruksi instance tidak bergantung pada langkah manual.
- Pastikan Elastic IP tetap terasosiasi ke instance NAT karena DNS publik
  menunjuk ke IP tersebut.
