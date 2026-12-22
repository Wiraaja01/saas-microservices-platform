# ADR-0003: AWS SSM Session Manager sebagai pengganti bastion dan SSH

- Status: Diterima
- Tanggal: 2026-12-22
- Konteks terkait: `docs/akses-kubectl.md`, `docs/jaringan.md`, `infra/aws/main.tf`

## Konteks

Appserver k3s dan host monitoring berada di private subnet tanpa public IP.
Admin tetap perlu akses shell untuk operasi dan akses `kubectl` ke API k3s di
`:6443`. Pilihan yang umum adalah bastion host dengan SSH, membuka SSH langsung
ke instance, atau mengekspos API k3s lewat DNAT. Semua opsi itu menambah port
masuk publik dan beban pengelolaan akses.

## Keputusan

Menghapus bastion/web proxy dan seluruh akses SSH dari internet. Appserver,
host monitoring, dan NAT instance memakai IAM instance profile dengan
`AmazonSSMManagedInstanceCore`. VPC memiliki tiga interface endpoint
(`ssm`, `ssmmessages`, `ec2messages`) di private subnet dengan security group
yang hanya membuka `:443` dari CIDR VPC. Akses admin memakai SSM Session
Manager, dan `kubectl` memakai SSM port forwarding ke `127.0.0.1:6443` dengan
autentikasi client certificate k3s.

## Konsekuensi

### Positif

- Tidak ada port SSH (22) atau API k3s (6443) yang terbuka ke internet, dan
  instance tidak membutuhkan public IP.
- Akses dikontrol lewat IAM (`ssm:StartSession`) dan tercatat di CloudTrail.
- Tidak perlu mengelola bastion host, patching bastion, atau membuka SG bastion.
- Jalur SSM lewat VPC endpoint tidak bergantung pada NAT untuk akses manajemen.

### Negatif / risiko

- Akses bergantung pada SSM agent di instance dan ketersediaan VPC endpoint.
  Kalau agent atau endpoint bermasalah, jalur masuk alternatif tidak tersedia.
- Session port forwarding tunduk pada idle timeout SSM (default 20 menit), jadi
  koneksi perlu dibuka ulang atau diberi keepalive.
- Operator perlu memasang AWS CLI dan `session-manager-plugin`, serta memiliki
  izin IAM yang benar.
- Ada biaya untuk tiga interface VPC endpoint.

## Alternatif yang dipertimbangkan

- **Bastion host + SSH**: butuh EC2 tambahan di public subnet, pembukaan port 22,
  pengelolaan key, dan patching bastion. Tidak dipilih karena menambah biaya dan
  permukaan serangan.
- **SSH langsung dengan public IP**: paling sederhana, tetapi mengekspos port 22
  ke internet.
- **DNAT NAT instance ke `:6443`**: membuka API k3s ke internet, jadi ditolak.
  Membuka `:6443` di security group appserver saja juga tidak cukup karena
  appserver tidak punya jalur masuk publik.

## Tindak lanjut

- Jaga kebijakan IAM least privilege untuk `ssm:StartSession` ke instance target.
- Pastikan backup kubeconfig dan prosedur rotasi client certificate k3s tersedia.
- Jika SSM agent gagal, gunakan prosedur troubleshooting di
  `docs/akses-kubectl.md` dan pertimbangkan jalur pemulihan darurat sebelum
  membuka port admin ke publik.
