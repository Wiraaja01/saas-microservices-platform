# Konfigurasi Jaringan & DNS

Dokumen ini merangkum **seluruh pengaturan network** yang dipakai project ini:
VPC dan subnet, route table, NAT instance beserta aturan `iptables` (DNAT +
MASQUERADE), security group, VPC endpoint SSM, sampai DNS untuk node dan
Kubernetes (CoreDNS).

Nilai di dokumen ini diambil dari Terraform, AWS API, dan kondisi live
instance/cluster (diverifikasi 1 Desember 2026). ID resource bisa berubah kalau
infrastruktur dibuat ulang; alamat IP dan aturan tetap menjadi acuan.

---

## 1. Ringkasan alamat

| Komponen | Nilai | Keterangan |
|---|---|---|
| VPC | `10.30.0.0/16` (`vpc-0f94ae793db7a8ffd`) | DNS support + DNS hostnames aktif |
| Public subnet | `10.30.1.0/24` (`subnet-01f09f24fa9a5ebff`) | `ap-southeast-3b`, `map_public_ip_on_launch` |
| Private subnet | `10.30.10.0/24` (`subnet-0bd809e7c5880b91a`) | `ap-southeast-3b`, tanpa public IP |
| Internet Gateway | `igw-022c1a3632ed53ba9` | Hanya untuk public subnet |
| NAT instance | `10.30.1.151` (`i-0412e710b0f5a661d`) | `t3.micro`, Elastic IP `15.232.223.13` |
| ENI NAT | `eni-0494e7890074e0a04` | Target default route private subnet |
| Appserver / k3s | `10.30.10.234` (`i-00850ac0625127d00`) | Control-plane k3s, tanpa public IP |
| Monitoring | `10.30.10.126` (`i-0b99f6f59e473312e`) | Tanpa public IP, akses via SSM |
| VPC resolver | `10.30.0.2` | AmazonProvidedDNS (CIDR VPC + 2) |
| Kubernetes DNS | `10.43.0.10` (`kube-dns`) | Service ClusterIP CoreDNS |
| Pod CIDR (k3s) | `10.42.0.0/16` | Default k3s |
| Service CIDR (k3s) | `10.43.0.0/16` | Default k3s |
| Cluster domain | `cluster.local` | Default k3s |

Route table:

| Route table | Subnet | Route |
|---|---|---|
| `rtb-0ac3992a5e226acd0` | public `subnet-01f09f24fa9a5ebff` | `10.30.0.0/16` → `local`, `0.0.0.0/0` → IGW |
| `rtb-005a29ba517a55d30` | private `subnet-0bd809e7c5880b91a` | `10.30.0.0/16` → `local`, `0.0.0.0/0` → `eni-0494e7890074e0a04` (NAT) |
| `rtb-00744ccd4f945696c` | tidak terasosiasi | Hanya route `local` |

Tidak ada NAT Gateway. NAT memakai EC2 + Elastic IP supaya lebih murah; konsekuensinya
instance tersebut harus dirawat (rule `iptables` dan `ip_forward`).

---

## 2. Topologi dan alur traffic

```mermaid
flowchart TB
    USER[Browser] -->|A tokenaiku.my.id| EIP[EIP 15.232.223.13]

    subgraph VPC[VPC 10.30.0.0/16]
        subgraph PUB[Public subnet 10.30.1.0/24]
            EIP --> NAT[NAT instance 10.30.1.151<br/>iptables DNAT + MASQUERADE]
            NAT --> IGW[Internet Gateway]
        end
        subgraph PRIV[Private subnet 10.30.10.0/24]
            APP[appserver 10.30.10.234<br/>k3s + Traefik]
            MON[monitoring 10.30.10.126]
            VPCE[VPC Endpoint SSM<br/>ssm / ssmmessages / ec2messages]
        end
    end

    NAT -->|DNAT :80/:443| APP
    APP -->|default route 0.0.0.0/0| NAT
    MON -->|default route 0.0.0.0/0| NAT
    APP -.->|admin access| VPCE
    MON -.->|admin access| VPCE
    IGW --> INTERNET[Internet]
```

Empat alur utama:

1. **Inbound publik (jalur aktif):** DNS `A` `tokenaiku.my.id` → EIP
   `15.232.223.13` → NAT instance → DNAT ke `10.30.10.234:80/443` → Traefik
   Ingress. Appserver tidak punya public IP dan tidak membuka port ke internet.
2. **Outbound private subnet:** appserver/monitoring → default route ke ENI NAT →
   `MASQUERADE` (SNAT ke `10.30.1.151`) → IGW. Dipakai untuk pull image,
   `apt`, dan akses internet lain.
3. **Admin/SSM:** tidak lewat internet. Instance memakai VPC Interface Endpoint
   (`ssm`, `ssmmessages`, `ec2messages`) dengan private DNS aktif, lalu diakses
   lewat SSM Session Manager / port-forward.
4. **DNS:** pod bertanya ke `10.43.0.10` (CoreDNS) → node `systemd-resolved` →
   resolver VPC `10.30.0.2`.

Alternatif **Cloudflare Tunnel** ada di repo (`kubernetes/cloudflare-tunnel/`)
dan bersifat opsional. Saat ini Deployment `cloudflared` di-scale `0`, jadi
jalur publik yang berjalan adalah DNS + NAT DNAT di atas.

---

## 3. Security group

| Security group | Inbound | Outbound |
|---|---|---|
| `aws_sg_nat` (`sg-07cb13f76a947e667`) | TCP `80`, `443` dari `0.0.0.0/0`; semua protokol dari `10.30.10.0/24` | Semua |
| `aws_sg_app` (`sg-0489d4203a1742f30`) | TCP `80`, `443` **hanya dari SG NAT** | Semua |
| `aws_sg_monitoring` (`sg-08e79d7a38da9a43c`) | TCP `3100`, `4317`, `4318`, `9009` dari `10.30.10.0/24` | Semua |
| `aws_sg_vpc_endpoint` (`sg-06080f686421e4bdf`) | TCP `443` dari `10.30.0.0/16` | Semua |
| `default` (`sg-0e9314b72868a5f4f`) | Self-reference | Semua |

Tidak ada aturan inbound SSH (22) maupun Kubernetes API (6443). Akses
administratif sepenuhnya lewat SSM.

VPC endpoint yang aktif (Interface, di private subnet, private DNS aktif):

- `com.amazonaws.ap-southeast-3.ssm`
- `com.amazonaws.ap-southeast-3.ssmmessages`
- `com.amazonaws.ap-southeast-3.ec2messages`

---

## 4. Konfigurasi NAT instance

### 4.1 Prasyarat di AWS

- Instance berada di public subnet dan punya Elastic IP.
- **Source/destination check dimatikan** (`source_dest_check = false` di
  Terraform). Tanpa ini, paket yang di-forward akan dibuang AWS.
- Security group NAT mengizinkan inbound `80/443` dari publik dan seluruh
  traffic dari `10.30.10.0/24`.
- Route table private mengarahkan `0.0.0.0/0` ke ENI NAT, bukan ke IGW.

### 4.2 IP forwarding

Aktif permanen di dua tempat (keduanya berisi nilai yang sama):

```bash
# /etc/sysctl.d/99-nat-forward.conf
net.ipv4.ip_forward=1
```

```bash
# /etc/sysctl.conf (baris 69)
net.ipv4.ip_forward=1
```

Terapkan dan verifikasi:

```bash
sudo sysctl --system
sysctl net.ipv4.ip_forward        # harus 1
```

### 4.3 Aturan iptables yang berjalan

Interface keluar adalah `ens5` (hasil `ip route show default`). Aturan live:

```text
# iptables -t nat -S
-P PREROUTING ACCEPT
-P INPUT ACCEPT
-P OUTPUT ACCEPT
-P POSTROUTING ACCEPT
-A PREROUTING ! -s 10.30.0.0/16 -p tcp -m tcp --dport 80  -j DNAT --to-destination 10.30.10.234:80
-A PREROUTING ! -s 10.30.0.0/16 -p tcp -m tcp --dport 443 -j DNAT --to-destination 10.30.10.234:443
-A POSTROUTING -o ens5 -j MASQUERADE
-A POSTROUTING -s 10.30.10.0/24 -o ens5 -j MASQUERADE

# iptables -S FORWARD
-P FORWARD ACCEPT
-A FORWARD -i ens5 -o ens5 -m state --state RELATED,ESTABLISHED -j ACCEPT
-A FORWARD -i ens5 -o ens5 -j ACCEPT
-A FORWARD -d 10.30.10.234/32 -p tcp -m tcp --dport 80  -j ACCEPT
-A FORWARD -d 10.30.10.234/32 -p tcp -m tcp --dport 443 -j ACCEPT
```

Penjelasan:

| Rule | Fungsi |
|---|---|
| `PREROUTING ... ! -s 10.30.0.0/16 ... DNAT` | Meneruskan traffic publik `:80/:443` ke appserver. `! -s 10.30.0.0/16` mencegah traffic dari dalam VPC (termasuk dari node itu sendiri) ikut di-DNAT dan berputar balik ke Traefik. |
| `POSTROUTING -s 10.30.10.0/24 -o ens5 MASQUERADE` | SNAT traffic private subnet agar bisa keluar lewat EIP NAT. |
| `POSTROUTING -o ens5 MASQUERADE` | Rule tambahan tanpa filter sumber. Tidak berbahaya, tetapi membuat semua traffic keluar `ens5` di-masquerade; bisa dirapikan. |
| `FORWARD ... ACCEPT` | Mengizinkan paket DNAT/forward. Kebetulan ada duplikat dari penerapan berulang; tidak mengubah perilaku. |

### 4.4 Persistensi

Aturan disimpan dengan `netfilter-persistent`:

```bash
sudo apt-get install -y iptables-persistent
sudo netfilter-persistent save     # menulis /etc/iptables/rules.v4
systemctl is-enabled netfilter-persistent   # enabled
systemctl is-active  netfilter-persistent   # active
```

File `/etc/iptables/rules.v4` berisi dump `*filter` dan `*nat` di atas, sehingga
aturan pulih otomatis setelah reboot.

> **Penting:** konfigurasi ini **belum** dideklarasikan sebagai `user_data` di
> `terraform/main.tf` (saat dokumen ini ditulis). Instance NAT yang dibuat ulang
> akan kehilangan aturan kecuali skrip di bawah dijalankan lagi. Lihat bagian 8.

### 4.5 Skrip penerapan idempoten

Jalankan sebagai root di NAT instance (lewat SSM). Skrip memakai `-C` supaya
tidak menambah rule duplikat.

```bash
#!/usr/bin/env bash
set -euo pipefail

APP_IP="10.30.10.234"
VPC_CIDR="10.30.0.0/16"
PRIV_CIDR="10.30.10.0/24"
IFACE="$(ip route show default | awk '{print $5; exit}')"

sysctl -w net.ipv4.ip_forward=1
grep -q '^net.ipv4.ip_forward=1' /etc/sysctl.d/99-nat-forward.conf 2>/dev/null \
  || echo 'net.ipv4.ip_forward=1' > /etc/sysctl.d/99-nat-forward.conf

# DNAT inbound 80/443, kecuali traffic dari dalam VPC
for port in 80 443; do
  iptables -t nat -C PREROUTING ! -s "$VPC_CIDR" -p tcp --dport "$port" \
    -j DNAT --to-destination "${APP_IP}:${port}" 2>/dev/null \
  || iptables -t nat -A PREROUTING ! -s "$VPC_CIDR" -p tcp --dport "$port" \
    -j DNAT --to-destination "${APP_IP}:${port}"
done

# SNAT outbound private subnet
iptables -t nat -C POSTROUTING -s "$PRIV_CIDR" -o "$IFACE" -j MASQUERADE 2>/dev/null \
  || iptables -t nat -A POSTROUTING -s "$PRIV_CIDR" -o "$IFACE" -j MASQUERADE

# Izinkan forward ke appserver
for port in 80 443; do
  iptables -C FORWARD -d "${APP_IP}/32" -p tcp --dport "$port" -j ACCEPT 2>/dev/null \
    || iptables -A FORWARD -d "${APP_IP}/32" -p tcp --dport "$port" -j ACCEPT
done
iptables -C FORWARD -i "$IFACE" -o "$IFACE" -m state --state RELATED,ESTABLISHED -j ACCEPT 2>/dev/null \
  || iptables -A FORWARD -i "$IFACE" -o "$IFACE" -m state --state RELATED,ESTABLISHED -j ACCEPT

netfilter-persistent save
```

Kalau ingin merapikan rule duplikat lebih dulu (opsional), kosongkan chain lalu
jalankan skrip:

```bash
sudo iptables -t nat -F POSTROUTING
sudo iptables -F FORWARD
```

Karena policy `FORWARD` adalah `ACCEPT`, pengosongan ini tidak memutus akses.

---

## 5. DNS di AWS dan node

### 5.1 DNSResolver VPC

- VPC dibuat dengan `enable_dns_support = true` dan `enable_dns_hostnames = true`.
- DHCP options set: `dopt-0473c132d4c6db9d5` (default). Resolver VPC tersedia di
  `10.30.0.2` dan menjadi DNS server untuk semua instance.
- Domain internal: `ap-southeast-3.compute.internal`.

### 5.2 systemd-resolved di node

Baik NAT maupun appserver memakai `systemd-resolved`:

```text
# /etc/resolv.conf (symlink ke stub systemd-resolved)
nameserver 127.0.0.53
options edns0 trust-ad
search ap-southeast-3.compute.internal
```

```text
# resolvectl status
Link 2 (ens5)
    Current DNS Server: 10.30.0.2
       DNS Servers: 10.30.0.2
        DNS Domain: ap-southeast-3.compute.internal
```

Jadi aplikasi di host bertanya ke stub `127.0.0.53`, diteruskan ke
`10.30.0.2`. Konfigurasi ini berasal dari DHCP AWS (netplan
`/etc/netplan/50-cloud-init.yaml`), jadi tidak perlu diubah manual.

---

## 6. DNS untuk Kubernetes (k3s / CoreDNS)

### 6.1 Komponen

```text
$ kubectl -n kube-system get svc kube-dns
NAME       TYPE        CLUSTER-IP   PORT(S)
kube-dns   ClusterIP   10.43.0.10   53/UDP,53/TCP,9153/TCP
```

- k3s menjalankan CoreDNS sebagai Deployment di namespace `kube-system`.
- Service `kube-dns` punya ClusterIP `10.43.0.10`; semua pod diarahkan ke IP ini.
- k3s memakai nilai default: cluster domain `cluster.local`, service CIDR
  `10.43.0.0/16`, pod CIDR `10.42.0.0/16`.
- Service `kube-dns` sengaja tidak diberi nama `coredns` agar kompatibel dengan
  konvensi Kubernetes.

### 6.2 Corefile

ConfigMap `kube-system/coredns` dikelola k3s (jangan diedit langsung):

```text
.:53 {
    errors
    health
    ready
    kubernetes cluster.local in-addr.arpa ip6.arpa {
      pods insecure
      fallthrough in-addr.arpa ip6.arpa
    }
    hosts /etc/coredns/NodeHosts {
      ttl 60
      reload 15s
      fallthrough
    }
    prometheus :9153
    cache 30
    loop
    reload
    loadbalance
    import /etc/coredns/custom/*.override
    forward . /etc/resolv.conf
}
import /etc/coredns/custom/*.server
```

Arti bagian penting:

| Bagian | Fungsi |
|---|---|
| `kubernetes cluster.local ...` | Menjawab nama service/pod `*.svc.cluster.local` dari API Kubernetes. |
| `hosts /etc/coredns/NodeHosts` | Memberi nama node dari file NodeHosts (saat ini berisi `10.30.10.234 ip-10-30-10-234`). |
| `forward . /etc/resolv.conf` | Meneruskan query eksternal ke resolver node (`10.30.0.2`). |
| `import .../*.override` | Menyisipkan konfigurasi tambahan **di dalam** server block utama. |
| `import .../*.server` | Menambahkan server block baru (zone terpisah). |

### 6.3 DNS yang dilihat pod

```text
$ kubectl -n microservice-app exec deploy/frontend -- cat /etc/resolv.conf
search microservice-app.svc.cluster.local svc.cluster.local cluster.local ap-southeast-3.compute.internal
nameserver 10.43.0.10
options ndots:5
```

Urutan pencarian: namespace pod → `svc.cluster.local` → `cluster.local` →
domain VPC. `ndots:5` membuat nama tanpa titik dicoba sebagai nama cluster
lebih dulu, lalu baru domain eksternal. Ini normal untuk Kubernetes.

### 6.4 Menambah DNS record kustom

Gunakan ConfigMap `coredns-custom` di `kube-system`. k3s otomatis meng-import
file `*.override` ke dalam server block utama.

Contoh menambahkan host internal `app.internal` → `10.30.10.234`:

```yaml
apiVersion: v1
kind: ConfigMap
metadata:
  name: coredns-custom
  namespace: kube-system
data:
  internal.override: |
    hosts {
      10.30.10.234 app.internal
      fallthrough
    }
```

Terapkan dan restart CoreDNS:

```bash
kubectl apply -f coredns-custom.yaml
kubectl -n kube-system rollout restart deployment coredns
kubectl -n kube-system rollout status deployment coredns
```

Kalau butuh meneruskan satu zone ke DNS server lain, pakai `*.server`:

```yaml
data:
  corp.server: |
    corp.example:53 {
      errors
      cache 30
      forward . 10.30.10.53
    }
```

### 6.5 DNS publik (nama domain aplikasi)

- `tokenaiku.my.id` → `A 15.232.223.13` (EIP NAT). Sudah terverifikasi lewat
  `getent hosts tokenaiku.my.id`.
- Traefik memilih Ingress berdasarkan header `Host`, sehingga DNAT ke
  `10.30.10.234:80/443` tetap menghasilkan routing yang benar.
- Alternatif Cloudflare Tunnel memakai `CNAME` ke
  `<tunnel-id>.cfargotunnel.com`, bukan `A` ke EIP. Jangan aktifkan keduanya
  untuk hostname yang sama tanpa perencanaan.

---

## 7. Verifikasi

Dari mesin lokal (butuh akses internet):

```bash
# DNS publik
getent hosts tokenaiku.my.id          # 15.232.223.13

# Jalur HTTPS end-to-end (sertifikat self-signed, jadi -k)
curl -kI https://tokenaiku.my.id      # HTTP/2 200
```

Dari NAT instance (via SSM):

```bash
sysctl net.ipv4.ip_forward                 # 1
iptables -t nat -S | grep -E 'DNAT|MASQUERADE'
iptables -S FORWARD
ip route show default
curl -sI http://10.30.10.234 | head -1     # dari NAT ke appserver
```

Dari appserver:

```bash
ip route                                   # default via 10.30.10.1 (ENI NAT)
resolvectl status | sed -n '1,12p'         # DNS 10.30.0.2
curl -sI https://github.com | head -1      # outbound internet lewat NAT
```

Dari dalam pod:

```bash
kubectl -n microservice-app exec deploy/frontend -- cat /etc/resolv.conf
kubectl -n microservice-app exec deploy/frontend -- nslookup kubernetes.default.svc.cluster.local
kubectl -n microservice-app exec deploy/frontend -- nslookup github.com
```

Cek aturan NAT dari luar tanpa DNS (opsional):

```bash
curl -kI --resolve tokenaiku.my.id:443:15.232.223.13 https://tokenaiku.my.id
```

---

## 8. Troubleshooting

| Gejala | Penyebab umum | Perbaikan |
|---|---|---|
| Private subnet tidak bisa internet | `ip_forward=0`, route table salah, atau source/dest check aktif | Cek `sysctl net.ipv4.ip_forward`, route `0.0.0.0/0` → ENI NAT, dan `sourceDestCheck` instance NAT |
| Inbound `:80/:443` timeout | Rule DNAT hilang setelah reboot / NAT dibuat ulang | Jalankan skrip di 4.5 lalu `netfilter-persistent save` |
| HTTP dari dalam VPC balik ke Traefik | DNAT tidak memakai filter `! -s 10.30.0.0/16` | Tambahkan lagi klausa `! -s 10.30.0.0/16` |
| DNAT jalan tapi tidak ada balasan | `FORWARD` menolak, atau SG app tidak mengizinkan SG NAT | Cek `iptables -S FORWARD` dan inbound `aws_sg_app` |
| Outbound keluar dengan IP salah | `MASQUERADE` memakai interface yang salah | Ambil interface dari `ip route show default` dan sesuaikan |
| SSM tidak bisa connect | Endpoint/SG/DNS privat bermasalah | Pastikan 3 endpoint `available`, SG endpoint membuka `443` dari VPC, dan instance punya role SSM |
| Pod tidak bisa resolve nama cluster | CoreDNS down / ConfigMap rusak | `kubectl -n kube-system get pods -l k8s-app=kube-dns`, cek log CoreDNS |
| Pod bisa resolve internal, gagal eksternal | Node tidak bisa mencapai `10.30.0.2` atau NAT putus | Tes `resolvectl query github.com` di node, lalu cek jalur NAT |
| DNS kustom tidak berlaku | ConfigMap salah nama/key atau CoreDNS belum di-restart | Key harus `*.override`/`*.server`, lalu rollout restart |

Perintah diagnosa cepat:

```bash
# AWS
aws ec2 describe-route-tables --filters Name=vpc-id,Values=vpc-0f94ae793db7a8ffd
aws ec2 describe-security-groups --filters Name=vpc-id,Values=vpc-0f94ae793db7a8ffd
aws ec2 describe-vpc-endpoints --filters Name=vpc-id,Values=vpc-0f94ae793db7a8ffd

# Kubernetes
kubectl -n kube-system get pods,svc
kubectl -n kube-system logs deploy/coredns --tail=50
kubectl -n kube-system get configmap coredns coredns-custom -o yaml
```

---

## 9. Catatan pemulihan dan rekomendasi

1. **Aturan NAT masih manual.** Jika instance NAT di-replace, jalankan skrip
   bagian 4.5 lewat SSM sebelum traffic publik dipulihkan. Sebaiknya aturan ini
   dipindahkan ke `user_data` Terraform (atau Ansible) agar tidak bergantung
   pada langkah manual.
2. **Elastic IP** harus tetap diasosiasikan ke instance NAT; DNS publik
   menunjuk ke IP ini.
3. **Jangan mengedit Corefile langsung.** Perubahan akan ditimpa k3s. Gunakan
   ConfigMap `coredns-custom`.
4. **Jangan menaruh token Cloudflare di Git.** Simpan sebagai Secret Kubernetes.
5. **NAT Gateway** bisa menjadi alternatif yang lebih tahan lama (managed),
   dengan biaya lebih tinggi; kalau dipakai, route private diarahkan ke NAT
   Gateway dan seluruh aturan `iptables` DNAT/MASQUERADE tidak lagi diperlukan.

---

## 10. Referensi file

| File | Isi |
|---|---|
| `terraform/main.tf` | VPC, subnet, route table, NAT/EIP, security group, VPC endpoint |
| `terraform/variables.tf` | CIDR VPC/subnet dan tipe instance |
| `terraform/outputs.tf` | ID instance, IP, SG, endpoint |
| `docs/arsitektur.md` | Gambaran arsitektur aplikasi dan jalur ingress |
| `docs/akses-kubectl.md` | Akses SSM dan kubeconfig |
| `kubernetes/ingress/` | Ingress Traefik untuk `tokenaiku.my.id` |
| `kubernetes/cloudflare-tunnel/` | Alternatif jalur publik via Cloudflare Tunnel |
