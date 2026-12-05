# Migrasi VPS ke VPS (produksi)

Panduan ini untuk memindahkan stack yang **sudah berjalan** di VPS lama ke VPS baru
yang lebih murah, tanpa mengganti domain. Dokumen ini berbeda dari
`docs/rencana-migrasi-vps.md` yang membahas perpindahan awal dari Railway + Supabase.

Status acuan: **5 Desember 2026**. Produksi berjalan di
`https://api.madsalesapp.my.id` dan sudah memakai PostgreSQL lokal di VPS lama.

---

## 1. Kondisi nyata saat ini

Hasil audit read-only pada VPS lama:

| Item | Nilai |
|---|---|
| Virtualisasi / OS | KVM, Ubuntu 24.04.5 LTS, kernel 6.8 |
| RAM / swap | 3,8 GiB / 2 GiB |
| Disk | 58 GB, terpakai 7,6 GB (14%) |
| Docker | 29.9.3, Compose v5.7.0 |
| Container produksi | `deploy-api-1`, `deploy-db-1`, `deploy-caddy-1` |
| Container monitoring | `deploy-uptime-kuma-1`, `deploy-dozzle-1`, `deploy-pghero-1` |
| `wa-worker` | Ada di compose, **tidak berjalan**; volume `deploy_wa_auth` tidak ada |
| PostgreSQL | 17.11, database `sales` = **236 MB**, 25 tabel |
| Pemakaian RAM | api 468 MB, db 316 MB, caddy 53 MB, monitoring ±500 MB |
| Image Docker | 2,58 GB |
| Volume Docker | 378 MB (`pgdata` 355 MB, `uptime_kuma` 6,2 MB, `caddy` 104 KB) |
| Log host | 103 MB |
| Repo | `/opt/sales-app`, HEAD `03a72fd` (27 Nov 2026), working tree bersih |
| Git remote | `https://github.com/BagasRinn/sales-app.git` |
| Domain API | `api.madsalesapp.my.id` A → `217.216.146.21`, TTL 3600 |
| DNS | NS `ns1.dnama.id`, `ns2.dnama.id` (SOA masih `a.misconfigured.dns.server.invalid`) |
| Admin web | `admin.madsalesapp.my.id` CNAME → Firebase Hosting |
| TLS | Caddy + Let's Encrypt, data sertifikat ada di volume `deploy_caddy_data` |
| Backup | manual 6 Nov saja, **plaintext**, tidak ada cron/systemd timer |

Baseline jumlah baris yang harus dibandingkan setelah restore:

| Tabel | Baris |
|---|---:|
| `users` | 52 |
| `customers` | 5.659 |
| `orders` | 8.427 |
| `products` | 10.515 |
| `order_items` | 26.463 |
| `imported_sales` | 234.419 |
| `stok_log` | 104.471 |

Ekstensi database: `plpgsql`, `pgcrypto`, `uuid-ossp`, `pg_stat_statements`.
Semuanya tersedia di image resmi `postgres:17`.

---

## 2. Keputusan sebelum membayar VPS baru

Ini bagian paling penting. VPS "lebih murah" sering berarti **NAT/shared IP**,
bukan IPv4 publik yang bisa dipakai langsung oleh Caddy.

### 2.1 Wajib dikonfirmasi ke provider baru

- [ ] **IPv4 dedicated atau NAT/shared?** Jika NAT, apakah provider bisa
      meneruskan port 80 dan 443 ke VPS?
- [ ] **Bisa mendaftarkan domain sendiri** di panel provider dan meneruskannya
      berdasarkan nama domain (seperti VPS Murah sekarang)?
- [ ] Port 80/443 tidak diblokir firewall/provider.
- [ ] Harga total sudah termasuk IPv4, snapshot, dan bandwidth. Jangan bandingkan
      harga paket saja.
- [ ] Kuota bandwidth / fair use / egress per bulan.
- [ ] KVM (bukan OpenVZ/LXC), **x86_64**, Ubuntu 24.04 LTS.
- [ ] Minimal **2 vCPU / 4 GB RAM / 40–60 GB NVMe**. Jika 2 GB, siapkan tuning
      PostgreSQL (bagian 10). Jika 1 GB, jangan dipakai untuk stack ini.
- [ ] Lokasi Indonesia (atau Singapura). Cek latensi ke pengguna.
- [ ] Akses root, port SSH, console/rescue, dan snapshot.
- [ ] Anda masih bisa mengubah DNS di panel `dnama.id` (NS domain saat ini).

### 2.2 Jebakan NAT

VPS lama memakai IP publik bersama `217.216.146.21`; di dalam VPS, IP-nya
`10.10.0.157`. Domain **wajib didaftarkan** di panel provider agar trafik
diteruskan. Kalau VPS baru juga NAT:

1. A record `api` cukup diarahkan ke IP publik provider baru.
2. Tetapi provider baru **harus** mengetahui domain `api.madsalesapp.my.id` dan
   meneruskan port 80/443 ke VPS baru.
3. Kalau provider baru tidak mendukung domain forwarding, opsi yang tersedia:
   - pilih provider lain yang memberi **IPv4 dedicated**, atau
   - pindahkan NS domain ke Cloudflare dan pakai **Cloudflare Tunnel**
     (`cloudflared`). Dengan cara ini VPS tidak perlu membuka port 80/443.
4. Jangan berasumsi TLS diterminasi di Caddy. Sebagian provider memutus TLS di
   proxy. Uji dengan:
   ```bash
   curl -vI https://api-baru.domainanda.my.id
   ```
   Kalau sertifikat yang keluar milik provider, bukan Let's Encrypt Caddy, ubah
   situs Caddy menjadi `http://{$API_DOMAIN}` dan andalkan TLS provider.

### 2.3 Pertahankan domain yang sekarang

**Jangan ganti `api.madsalesapp.my.id`.** Selama domain tetap:

- tiga `config.dart` (mobile, sales web, admin web) tidak perlu diubah,
- APK/IPA lama tetap jalan,
- CORS dan cookie admin web tetap valid,
- Firebase Hosting dan CNAME `admin.madsalesapp.my.id` tidak tersentuh.

Mengganti domain berarti rebuild web + mobile, update CORS, dan distribusi ulang
aplikasi ke semua perangkat. Itu memperbesar risiko dan downtime.

### 2.4 Evaluasi paket "NAT 8GB" — Rp120.000/bulan

Gambar kedua mengonfirmasi hal penting: paket ini **OpenVZ 7**, bukan KVM.

| Item | Paket baru | VPS lama |
|---|---|---|
| Virtualisasi | **OpenVZ 7** | **KVM** |
| RAM | 8 GB | 3,8 GB |
| vCPU | 4 | 2 |
| Disk | 100 GB SSD | 58 GB |
| Bandwidth | 3 TB | tidak tercatat |
| IPv4 | Shared | Shared/NAT |
| IPv6 | 1 dedicated | tidak ada |
| Domain forwarding | 20 VDF records | lewat panel provider |
| Lokasi | Bogor (99,2%) / Jakarta untuk produksi | Indonesia |
| Dukungan | **Tanpa dukungan teknis** | — |
| Harga | Rp120.000/bulan | cek tagihan aktual |

**Kelebihan:** RAM dua kali lipat, disk lebih besar, 4 vCPU, dan 3 TB bandwidth.
Dengan 8 GB, setting PostgreSQL sekarang (`shared_buffers=1GB`,
`effective_cache_size=2GB`) tidak perlu diturunkan; monitoring juga lega.

**Mengapa paket ini berisiko untuk produksi:**

1. **OpenVZ 7 berbagi kernel host.** Docker di dalam OpenVZ sering tidak
   didukung atau terbatas: `overlay2`, cgroup, systemd, dan build image bisa
   gagal. Seluruh stack ini bergantung pada Docker Compose (`db`, `api`, `caddy`,
   `wa-worker`). Kalau Docker tidak jalan, tidak ada aplikasi.
2. **Tanpa dukungan teknis.** Kalau Docker, domain forwarding, atau TLS bermasalah,
   tidak ada yang bisa dimintai bantuan.
3. **Larangan "VPN & PROXY private maupun public".** Caddy adalah reverse proxy.
   Walaupun dipakai internal, wording provider bisa ditafsirkan luas. Konfirmasi
   sebelum bayar.
4. **Uptime 99,2%** untuk Bogor berarti sekitar **5,8 jam downtime per bulan**.
   Untuk aplikasi order sales, ini kurang bagus. Paket produksi disarankan di
   Jakarta, tetapi tetap tanpa SLA/support.
5. **20 VDF Records** adalah record domain forwarding, bukan 20 port forwarding
   mentah. Kemungkinan provider meneruskan trafik di layer HTTP/TLS, bukan TCP
   passthrough seperti VPS lama. Perilaku TLS, WebSocket, dan upload besar harus
   diuji.
6. **8 GB di OpenVZ bisa overcommit.** Angka RAM/vCPU tidak selalu sepadan dengan
   performa nyata karena resource dibagi dengan container lain.

**Kesimpulan:** paket ini **tidak disarankan** untuk produksi apa adanya. Lebih
aman:

- minta provider VPS lama **upgrade paket KVM** ke 8 GB/4 vCPU/100 GB (biasanya
  bisa resize tanpa pindah server), atau
- cari paket **KVM 8 GB** dari provider lain, walaupun sedikit lebih mahal.

Kalau tetap ingin mencoba paket OpenVZ ini, **jangan bayar setahun** dan jangan
pindahkan produksi sebelum semua uji berikut lolos di VPS percobaan.

**Uji Docker/OpenVZ setelah VPS aktif:**

```bash
systemd-detect-virt          # harus jelas; openvz berarti container
uname -r                     # OpenVZ 7 biasanya kernel 3.10
docker info | grep -E 'Storage Driver|Cgroup|Kernel'
docker run --rm hello-world
docker compose version

# Uji yang benar-benar dipakai:
cd /opt/sales-app/deploy
docker compose -p deploy --env-file .env.production -f compose.prod.yaml build api
docker compose -p deploy --env-file .env.production -f compose.prod.yaml up -d db
docker compose -p deploy --env-file .env.production -f compose.prod.yaml up -d api caddy
```

Kalau `docker info` memakai `vfs` (bukan `overlay2`), build dan I/O akan lambat
dan boros disk. Kalau Docker gagal total, hentikan rencana migrasi.

**Uji domain forwarding setelah VPS aktif:**

1. Tambahkan subdomain uji, misalnya `new-api.madsalesapp.my.id`, di panel
   provider.
2. Arahkan A record ke IP publik provider.
3. Dari luar VPS:
   ```bash
   dig +short new-api.madsalesapp.my.id
   curl -vI https://new-api.madsalesapp.my.id
   openssl s_client -connect new-api.madsalesapp.my.id:443 \
     -servername new-api.madsalesapp.my.id </dev/null 2>/dev/null \
     | openssl x509 -noout -issuer -subject
   ```
4. Perhatikan **issuer** sertifikat:
   - Let's Encrypt/Caddy → berarti 443 diteruskan sebagai TCP passthrough.
   - Nama provider/Cloudflare → berarti TLS diterminasi di provider; `Caddyfile`
     harus diubah menjadi `http://`.
5. Uji upload file 80 MB dan request panjang (import Excel), karena sebagian
   reverse proxy provider punya batas body/timeout.
6. Uji WebSocket jika nanti memakai fitur realtime.

**Soal harga:** Rp120.000 final untuk 8 GB memang murah, tetapi kalau VPS lama
adalah NAT 4 GB/60 GB, tagihan aktualnya kemungkinan sekitar
Rp100.000–105.000/bulan. Berarti ini **bukan lebih murah**, melainkan upgrade
spesifikasi dengan tambahan ±Rp15.000–20.000/bulan. Bandingkan dengan tagihan
lama yang sebenarnya, bukan hanya estimasi di dokumen.

### 2.5 Evaluasi Helipod VPS

Helipod (PT Samudra Inovasi Terpadu, Jakarta) menjual VPS dengan root access,
SLA 99,9%, support 24/7, pembayaran QRIS/VA, aktivasi instan, dan backup gratis
1 bulan. Ini profil yang jauh lebih cocok untuk produksi dibanding paket OpenVZ
tanpa support.

**Paket Jakarta yang relevan (harga tampil per bulan, dibayar tahunan):**

| Paket | vCPU | RAM | Disk | Bandwidth | Harga/bulan |
|---|---:|---:|---:|---:|---:|
| VPS B - Jakarta | 2 | 4 GB | 60 GB | 1,5 TB | Rp95.120 |
| VPS C - Jakarta | 2 | 4 GB | 70 GB | 2,0 TB | Rp129.520 |
| **VPS D - Jakarta** | **2** | **8 GB** | **80 GB** | **2,5 TB** | **Rp155.120** |
| VPS E - Jakarta | 2 | 8 GB | 100 GB | 3,0 TB | Rp189.520 |
| VPS Core S - Jakarta | 4 | 8 GB | 180 GB | 5,0 TB | Rp409.410 |
| Unlimited A - Jakarta | 2 | 4 GB | 60 GB | unlimited | Rp146.965 |
| Unlimited B - Jakarta | 2 | 8 GB | 80 GB | unlimited | Rp228.565 |

Catatan harga: halaman pricing menyebut angka VPS adalah **per bulan jika
dibayar tahunan**. Promo "free backup + free domain" juga terbatas waktu.
Konfirmasi di checkout apakah ada opsi bulanan dan berapa total sebenarnya
sebelum membayar.

**Temuan penting — shared IPv4 Helipod aman untuk Caddy:**

Dokumentasi resmi Helipod menyatakan:

- route HTTP/HTTPS dicocokkan berdasarkan nama domain, jadi banyak VPS berbagi
  port 80/443;
- **HTTPS diteruskan apa adanya ke VPS (passthrough); sertifikat tetap di VPS**;
- path `/.well-known/acme-challenge/` selalu diteruskan ke port 80 di dalam VPS,
  sehingga Let's Encrypt bisa menerbitkan sertifikat.

Artinya `Caddyfile` yang sekarang **tidak perlu diubah** dan tetap bisa memakai
TLS sendiri. Ini berbeda dari paket OpenVZ/VDF yang perilaku TLS-nya belum jelas.

**Konfigurasi domain di panel Helipod:**

1. Tambah route **HTTP**, port publik 80, internal 80, domain
   `api.madsalesapp.my.id`.
2. Jalankan Caddy sampai sertifikat terbit.
3. Setelah HTTPS di dalam VPS hidup, tambah route **HTTPS**, port publik 443,
   internal 443, domain yang sama.
4. Arahkan A record `api` ke **Public Endpoint** yang ditampilkan panel, bukan ke
   IP internal VPS.
5. Satu domain hanya boleh diarahkan ke satu VPS. Pastikan route lama di VPS
   lama/panel lama dihapus saat cutover agar tidak ditolak.

**Yang perlu dikonfirmasi / diuji:**

- [ ] Plan card saat checkout menyebut **Shared IPv4 atau Dedicated IPv4**.
      Keduanya bisa dipakai, tetapi shared berarti wajib route domain di panel.
- [ ] Virtualisasi: Helipod tidak menulis "KVM" di halaman VPS, tetapi menyediakan
      OS Linux **dan Windows** serta resource terisolasi. Windows di VPS praktis
      menandakan KVM, bukan OpenVZ. Tetap cek `systemd-detect-virt` setelah aktif.
- [ ] Port speed paket reguler hanya **20–30 Mbps** (paket Unlimited sampai
      200 Mbps). Ukur kebutuhan upload PDF/import Excel; 80 MB di 20 Mbps sekitar
      30 detik.
- [ ] Kuota bandwidth 1,5–3 TB. Cukup untuk aplikasi ini, tetapi pantau.
- [ ] Backup gratis hanya 1 bulan dan snapshot terbatas. Tetap jalankan
      `pg_dump` terenkripsi ke lokasi lain.
- [ ] Uji Docker: `docker info` harus memakai `overlay2`, bukan `vfs`.
- [ ] Uji WebSocket dan upload besar walau dokumentasi menyebut HTTPS passthrough.

**Rekomendasi:**

- Jika tujuan **hanya menekan biaya**: VPS B Jakarta (4 GB/60 GB) hampir sama
  dengan VPS sekarang, harga Rp95.120/bulan. Penghematan tipis dan migrasi
  tetap berisiko; belum tentu sepadan.
- Jika tujuan **upgrade ke 8 GB**: **VPS D Jakarta** adalah pilihan paling masuk
  akal. Rp155.120/bulan, 2 vCPU, 8 GB, 80 GB, 2,5 TB. Disk 80 GB sudah jauh di
  atas pemakaian sekarang (7,6 GB).
- Jika upload/download besar atau kuota bandwidth jadi masalah: Unlimited B
  (8 GB, IP dedicated, 200 Mbps) Rp228.565/bulan.
- Dibanding paket OpenVZ Rp120.000: Helipod Rp35.000/bulan lebih mahal untuk
  8 GB, tetapi mendapat KVM, support, SLA 99,9%, backup, dan TLS passthrough
  yang jelas. Untuk produksi, selisih itu sepadan.

**Risiko Helipod:** perusahaan masih muda (berdiri 2025). Jangan bayar tahunan
penuh untuk produksi sebelum uji satu bulan. Mulai dari paket bulanan, uji
Docker + TLS + restore, baru pindahkan.

### 2.6 VPS Murah (provider sekarang) — akun baru atau upgrade?

VPS produksi sekarang sudah di VPS Murah: KVM, 4 GB RAM, 2 vCPU, 60 GB NVMe,
NAT/shared IPv4, sekitar **Rp102.500/bulan** dengan rumus komponen.

VPS Murah memakai KVM (bukan OpenVZ), NVMe, port 1 Gbps, klaim uptime 99,9%,
support 24/7, dan pembayaran QRIS. Stack Docker Compose aman di atasnya.

**Harga rakit per komponen:**

`(vCPU × Rp2.500) + (RAM × Rp5.000) + (disk × Rp1.500) − Rp12.500`

| Konfigurasi | Harga/bulan |
|---|---:|
| 2 vCPU / 4 GB / 60 GB (sekarang) | Rp102.500 |
| 2 vCPU / 8 GB / 80 GB | Rp152.500 |
| 2 vCPU / 8 GB / 100 GB | Rp182.500 |
| 4 vCPU / 8 GB / 120 GB | Rp217.500 |

IP dedicated opsional: konfigurator menulis **Rp20.000/bulan**, halaman harga
menulis **Rp30.000/bulan**. Konfirmasi angka final di checkout.

**Akun baru tidak membuat harga lebih murah.** Tarif per komponen sama untuk
semua akun; tidak ada harga khusus perusahaan di halaman VPS Murah. Akun baru
berarti VPS baru, IP/NAT dan port baru, serta tagihan ganda selama migrasi.
Untuk tujuan hemat biaya, ini justru lebih mahal daripada upgrade di tempat.

**Cara paling murah dan aman: upgrade VPS yang sekarang.**

FAQ VPS Murah menyatakan vCPU, RAM, dan disk bisa ditambah lewat area klien.
Jika benar bisa resize tanpa reinstall:

- tidak perlu pindah data,
- tidak perlu ganti DNS,
- tidak perlu menerbitkan sertifikat baru,
- downtime hanya reboot singkat.

Ajukan upgrade ke **8 GB RAM / 80 GB NVMe** (tambah ±Rp50.000/bulan) atau
**8 GB / 100 GB** (tambah ±Rp80.000/bulan). Konfirmasi ke support bahwa disk
bisa diperbesar tanpa menghapus volume.

**Jika tujuan akun baru adalah billing perusahaan**, jangan pindahkan produksi.
Minta support mengubah data pemilik/tagihan ke badan usaha, atau buat akun
perusahaan untuk layanan berikutnya. Harga tidak berubah.

**Jika tetap ingin VPS baru di akun baru:**

- Pilih 2 vCPU / 8 GB / 80 GB (Rp152.500) atau 4 vCPU / 8 GB / 120 GB
  (Rp217.500).
- Pertimbangkan **IP dedicated** (+Rp20.000–30.000) agar Caddy memegang 80/443
  langsung tanpa bergantung pada port forwarding NAT.
- Konfirmasi port 80/443 bisa dibuka dan domain `api.madsalesapp.my.id` bisa
  dipetakan ke VPS baru. Halaman NAT VPS Murah sendiri menyarankan IP dedicated
  untuk website publik dengan domain sendiri.
- Uji `docker info` (harus `overlay2`), restore database, dan route
  `new-api.madsalesapp.my.id` sebelum cutover.
- Jangan bayar setahun penuh. Halaman syarat & ketentuan VPS Murah masih berupa
  kerangka awal dan testimoni situs masih placeholder, jadi perlakukan sebagai
  provider baru: mulai bulanan, simpan backup terenkripsi di luar VPS.

### 2.7 Rencana eksekusi VPS Murah 8 GB di akun baru

**Pesanan yang disarankan:**

- Akun baru atas nama perusahaan.
- Lokasi **Indonesia (Jakarta)**.
- OS **Ubuntu 24.04 LTS**, bukan 26.04, agar sama dengan produksi.
- **2 vCPU / 8 GB / 80 GB NVMe** = Rp152.500/bulan. 4 vCPU belum perlu; beban
  sekarang hanya 2 vCPU dan pemakaian RAM ±1,5 GB.
- Masa aktif **1 bulan**, jangan tahunan.
- IP dedicated hanya jika provider tidak bisa meneruskan 80/443 pada NAT.

**Tanyakan ke support sebelum bayar:

1. Konfigurasi ini mendapat **IPv4 dedicated atau NAT/shared**?
2. Kalau NAT, apakah **port 80 dan 443** bisa diteruskan ke VPS ini?
3. Apa **public endpoint, port SSH, dan rentang port NAT**-nya?
4. Bisa daftarkan `new-api.madsalesapp.my.id` untuk uji coba?
5. Saat cutover, bisa pindahkan `api.madsalesapp.my.id` dari VPS lama ke VPS
   baru tanpa mengganti nameserver?
6. Apakah ada console/rescue dan snapshot?

**Dua model cutover yang mungkin:**

| Model | Yang diubah saat cutover | DNS |
|---|---|---|
| Shared IP yang sama + domain forwarding | target domain di panel provider | tidak berubah |
| IP publik baru / IP dedicated | A record `api` + route domain | TTL 300, lalu ganti A |

Karena VPS sekarang memakai NAT/domain forwarding di `217.216.146.21`, model
pertama lebih mungkin. Turunkan tetap TTL ke 300 sebagai pengaman.

**Urutan waktu:**

- **H-3:** buat akun, order VPS, kirim detail akses, uji Docker.
- **H-2:** backup baru, transfer, restore, jalankan stack dengan
  `RUN_SCHEDULER=false`, uji lewat `new-api`.
- **H-1:** regresi penuh (login, order, stok, laporan, upload PDF, CORS),
  pre-build image, umumkan maintenance.
- **Hari-H:** stop API lama, dump final, restore, ubah forwarding/DNS, start API,
  verifikasi dari jaringan luar.
- **H+1 s/d H+7:** pantau, simpan VPS lama untuk rollback, baru batalkan.

Perintah teknisnya sudah ada di bagian 5–9. Yang wajib dijaga:

- `SECRET_KEY` sama persis agar user tidak logout.
- `API_DOMAIN` sementara diubah ke `new-api.madsalesapp.my.id` saat uji, lalu
  dikembalikan ke `api.madsalesapp.my.id` saat cutover.
- `PUBLIC_BASE_URL` dan `CORS_ORIGINS` tetap seperti produksi.
- Commit yang dipakai di VPS baru tetap `03a72fd` sampai cutover selesai.
- Jangan menyalakan `wa-worker` jika memang belum dipakai.

### 2.8 Jika tim provider menawarkan migrasi data

Support VPS Murah menawarkan pemindahan data ke VPS baru di akun tujuan.
Hati-hati: "data" bisa berarti dua hal yang sangat berbeda.

| Metode | Risiko | Yang harus dipastikan |
|---|---|---|
| Snapshot / disk image utuh | Rendah jika cold snapshot | Docker volume, `.env`, sertifikat, cron, user ikut |
| Copy file / rsync volume | **Tinggi** untuk PostgreSQL | Database harus berhenti atau pakai `pg_dump` |
| Install ulang + copy data | Sedang | Stack, permission, versi image, dan config harus dibuat ulang |

**Jangan menyerahkan produksi tanpa jawaban ini:**

- [ ] Metode migrasi: snapshot utuh atau copy file?
- [ ] Apakah `deploy_pgdata` dan `deploy_caddy_data` ikut?
- [ ] Apakah `.env.production`, `Caddyfile`, `compose.prod.yaml`, dan
      `deploy/bulletins` ikut?
- [ ] Database berhenti dulu sebelum copy, atau dump logis?
- [ ] Estimasi downtime dan biaya?
- [ ] VPS lama tetap aktif minimal 7 hari untuk rollback?
- [ ] IP publik/port SSH baru, dedicated atau NAT, dan 80/443 terbuka?
- [ ] Domain forwarding `api.madsalesapp.my.id` ikut dipindah, atau diubah
      manual?
- [ ] Bisa uji `new-api.madsalesapp.my.id` sebelum `api` dipindah?

**Pengaman wajib, walau provider yang memindahkan:**

1. Buat `pg_dump` sendiri sebelum proses dimulai.
2. Simpan `.env.production` dan `caddy_data` di luar VPS.
3. Catat row count baseline.
4. Jangan hapus VPS lama sampai verifikasi 7 hari.
5. Jangan memberi password root lewat chat; gunakan reset password setelah
   migrasi selesai.
6. Setelah migrasi, cek issuer TLS harus Let's Encrypt/Caddy, bukan sertifikat
   provider.
7. Uji login, order, stok, laporan, upload PDF, dan CORS dari perangkat luar.

Jika provider hanya menyalin file dari VPS yang sedang berjalan, lebih aman
minta mereka berhenti kan `api` dan `db` sebentar, atau gunakan dump logis yang
sudah kita siapkan. Menyalin direktori `pgdata` yang hidup bisa menghasilkan
database rusak.

---

## 3. Yang harus dibawa

| Item | Lokasi lama | Cara pindah | Wajib? |
|---|---|---|---|
| Database | volume `deploy_pgdata` | `pg_dump` → `pg_restore` (bukan copy volume) | Ya |
| Rahasia aplikasi | `deploy/.env.production` | salin utuh, mode 600 | Ya |
| Rahasia monitoring | `deploy/.env.monitoring` | salin | Jika monitoring dipakai |
| Konfigurasi backup | `deploy/backup.env` | salin / buat ulang | Ya |
| PDF bulletin | `deploy/bulletins/` | `tar` | Ya (walau sekarang kosong) |
| Repo + konfigurasi | `/opt/sales-app` | `git clone` + file deploy | Ya |
| Sertifikat Caddy | volume `deploy_caddy_data` | `tar` volume | Disarankan |
| Data Uptime Kuma | volume `deploy_uptime_kuma_data` | `tar` volume | Opsional |
| Sesi WhatsApp | volume `deploy_wa_auth` | tidak ada saat ini | Tidak ada |
| Backup lama | `/var/backups/sales` | salin ke luar VPS | Ya, untuk arsip |
| Host hardening | user, SSH, UFW, fail2ban, swap | ulangi via `deploy/bootstrap-vps.sh` | Ya |

Catatan penting:

- **`SECRET_KEY` harus sama persis** agar semua user tidak logout. Verifikasi
  dengan hash, jangan menampilkan nilainya:
  ```bash
  sudo grep '^SECRET_KEY=' /opt/sales-app/deploy/.env.production | sha256sum
  ```
- `POSTGRES_PASSWORD` dan `DATABASE_URL` harus cocok. Paling aman salin
  `.env.production` utuh.
- `INTERNAL_API_KEY` harus sama di `api` dan `wa-worker`.
- `API_DOMAIN`, `PUBLIC_BASE_URL`, dan `CORS_ORIGINS` tetap sama.
- `STORAGE_PROVIDER=local` dan `LOCAL_STORAGE_DIR=/data/bulletins`; isi folder
  `deploy/bulletins` ikut dipindahkan.
- Jangan pernah commit `.env.production`, `backup.env`, atau `.env.monitoring`.

---

## 4. Persiapan H-1

- [ ] Turunkan TTL A record `api` dari 3600 ke **300 detik** di panel DNS.
      Tunggu minimal 24 jam dan verifikasi TTL baru.
- [ ] Buat backup baru, terenkripsi, dan simpan **di luar VPS lama**.
- [ ] Uji restore backup itu ke database percobaan (bisa di VPS baru).
- [ ] Simpan `.env.production`, `backup.env`, dan private key `age` di password
      manager. Jangan hanya mengandalkan file di server.
- [ ] Catat baseline row count (bagian 1) dan commit Git yang sedang berjalan.
- [ ] Pastikan akses ke panel DNS `dnama.id`, panel provider lama/baru, Firebase,
      dan GitHub.
- [ ] Siapkan SSH key untuk VPS baru; jangan mematikan login root sebelum key
      `deploy` terbukti bisa dipakai.
- [ ] Tentukan jadwal cutover di luar jam sales. Perkirakan downtime 15–30 menit.
- [ ] Pre-build image di VPS baru sebelum cutover agar saat cutover tidak perlu
      build dari nol.
- [ ] Siapkan rollback: DNS lama, akses SSH lama, dan API lama masih bisa
      dinyalakan.

Perbaiki dulu temuan backup: saat ini tidak ada cron/systemd timer dan dump lama
masih plaintext. Jalankan `deploy/backup.sh` dengan `AGE_RECIPIENT` diisi, lalu
pasang timer. Backup yang belum pernah diuji restore belum bisa disebut backup.

---

## 5. Ekspor dari VPS lama

Jalankan sebagai user `deploy` di `/opt/sales-app/deploy`. Ganti `STAMP` sesuai
kebutuhan.

```bash
cd /opt/sales-app/deploy

STAMP="$(date -u +%Y%m%dT%H%M%SZ)"
OUT="$HOME/migrasi-$STAMP"
mkdir -p "$OUT"
chmod 700 "$OUT"

# 1) Hentikan penulis supaya dump konsisten.
#    Caddy boleh tetap hidup; API akan membalas 502 selama proses.
docker compose -p deploy --env-file .env.production -f compose.prod.yaml \
  stop api wa-worker

# 2) Dump logis. Gunakan pg_dump dari container postgres:17,
#    jangan dari pg_dump versi lain di host.
docker compose -p deploy --env-file .env.production -f compose.prod.yaml \
  exec -T db sh -c 'pg_dump -U "$POSTGRES_USER" -d "$POSTGRES_DB" \
    --format=custom --compress=9 --no-owner --no-privileges' \
  > "$OUT/sales.dump"

# 3) Validasi arsip sebelum dianggap sah.
docker compose -p deploy --env-file .env.production -f compose.prod.yaml \
  exec -T db pg_restore --list < "$OUT/sales.dump" > /dev/null

# 4) Konfigurasi dan rahasia.
FILES=".env.production Caddyfile compose.prod.yaml"
[ -f backup.env ] && FILES="$FILES backup.env"
[ -f .env.monitoring ] && FILES="$FILES .env.monitoring"
tar -C /opt/sales-app/deploy -czf "$OUT/deploy-config.tar.gz" $FILES

# 5) PDF bulletin.
if [ -d /opt/sales-app/deploy/bulletins ]; then
  tar -C /opt/sales-app/deploy/bulletins -czf "$OUT/bulletins.tar.gz" .
fi

# 6) Sertifikat Caddy (opsional, mempercepat TLS di VPS baru).
docker run --rm -v deploy_caddy_data:/data:ro -v "$OUT":/backup alpine \
  tar -C /data -czf /backup/caddy_data.tar.gz .

# 7) Data Uptime Kuma (opsional, agar monitor/histori tidak hilang).
docker run --rm -v deploy_uptime_kuma_data:/data:ro -v "$OUT":/backup alpine \
  tar -C /data -czf /backup/uptime_kuma_data.tar.gz .

# 8) Checksum.
( cd "$OUT" && sha256sum * > SHA256SUMS )

# 9) Kalau ini baru uji coba (belum cutover), nyalakan API lama lagi.
docker compose -p deploy --env-file .env.production -f compose.prod.yaml start api
```

Pindahkan folder `$OUT` ke VPS baru. Kalau kedua VPS bisa saling SSH:

```bash
rsync -avP -e "ssh -p <PORT-SSH-BARU>" \
  "$OUT/" deploy@<IP-VPS-BARU>:/home/deploy/migrasi/
```

Kalau tidak, unduh ke laptop lalu unggah:

```powershell
scp -P 20155 -i $env:USERPROFILE\.ssh\id_ed25519_madsales `
  -r deploy@217.216.146.21:~/migrasi-* .
```

Setelah transfer, hapus salinan sementara yang berisi rahasia dari laptop bila
sudah aman tersimpan di password manager.

---

## 6. Siapkan VPS baru

### 6.1 Bootstrap

Dari laptop:

```bash
scp deploy/bootstrap-vps.sh root@<IP-VPS-BARU>:/root/
ssh root@<IP-VPS-BARU> \
  "SSH_PORT=<PORT-SSH> SSH_PUBKEY='$(cat ~/.ssh/id_ed25519_madsales.pub)' \
   bash /root/bootstrap-vps.sh"
```

Di Windows PowerShell, gunakan:

```powershell
$pub = Get-Content "$env:USERPROFILE\.ssh\id_ed25519_madsales.pub" -Raw
ssh root@<IP-VPS-BARU> "SSH_PORT=<PORT-SSH> SSH_PUBKEY='$pub' bash /root/bootstrap-vps.sh"
```

Skrip memasang user `deploy`, sudo, Docker, UFW, fail2ban, update otomatis,
timezone `Asia/Makassar`, dan swap 2 GB. Jangan mematikan login root sebelum
login `deploy` berhasil.

### 6.2 Repo dan konfigurasi

```bash
sudo mkdir -p /opt/sales-app
sudo chown deploy:deploy /opt/sales-app
git clone https://github.com/BagasRinn/sales-app.git /opt/sales-app
cd /opt/sales-app

# Pakai commit yang sama dengan produksi saat ini agar tidak ada perubahan
# perilaku di tengah migrasi. Setelah stabil, baru update ke main terbaru.
git checkout 03a72fd

cd deploy
cp ~/migrasi/deploy-config.tar.gz .
tar -xzf deploy-config.tar.gz
chmod 600 .env.production
[ -f backup.env ] && chmod 600 backup.env
[ -f .env.monitoring ] && chmod 600 .env.monitoring
```

Letakkan `sales.dump` di `/home/deploy/migrasi/`; file itu dipakai langsung
pada langkah restore, bukan diekstrak.

### 6.3 Sesuaikan resource bila RAM baru 2 GB

`compose.prod.yaml` sekarang memakai `shared_buffers=1GB` dan
`effective_cache_size=2GB`. Di VPS 2 GB, turunkan agar tidak OOM:

```yaml
- shared_buffers=256MB
- effective_cache_size=768MB
- maintenance_work_mem=128MB
```

Di VPS 4 GB ke atas, termasuk paket NAT 8 GB, nilai sekarang boleh
dipertahankan. Monitoring (`uptime-kuma`, `dozzle`, `pghero`) memakai ±500 MB;
kalau RAM 2 GB, jalankan monitoring secara terpisah atau lewati dulu.

### 6.4 Restore database

```bash
cd /opt/sales-app/deploy
docker compose -p deploy --env-file .env.production -f compose.prod.yaml up -d db

# Tunggu healthy.
docker compose -p deploy --env-file .env.production -f compose.prod.yaml ps

# Salin dump ke container.
docker compose -p deploy --env-file .env.production -f compose.prod.yaml \
  exec -T db sh -c 'cat > /tmp/restore.dump' < ~/migrasi/sales.dump

# Kosongkan schema public (dump Supabase/Postgres memuat CREATE SCHEMA public).
docker compose -p deploy --env-file .env.production -f compose.prod.yaml \
  exec -T db sh -c 'psql -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d "$POSTGRES_DB" \
    -c "DROP SCHEMA public CASCADE;"'

# Restore.
docker compose -p deploy --env-file .env.production -f compose.prod.yaml \
  exec -T db sh -c 'pg_restore -U "$POSTGRES_USER" -d "$POSTGRES_DB" \
    --no-owner --no-privileges --exit-on-error /tmp/restore.dump'

# Opsional.
docker compose -p deploy --env-file .env.production -f compose.prod.yaml \
  exec -T db sh -c 'psql -U "$POSTGRES_USER" -d "$POSTGRES_DB" -c "VACUUM ANALYZE;"'
```

Jika memakai `deploy/restore.sh`, skrip itu menghapus schema `public` dan
menyalakan API; aman dipakai setelah API pernah dibuat. Untuk restore awal,
perintah manual di atas lebih terkontrol.

Role database **tidak ikut** `pg_dump` (hanya schema/data di database). Role
`sales_app` dibuat otomatis oleh `POSTGRES_USER`, tetapi role `pghero` yang
dipakai monitoring tidak. Setelah restore, buat ulang bila pghero tetap dipakai:

```bash
docker compose -p deploy --env-file .env.production -f compose.prod.yaml \
  exec -T db psql -U "$POSTGRES_USER" -d postgres -c \
  "CREATE ROLE pghero LOGIN PASSWORD 'GANTI_PASSWORD_PGHERO'; \
   GRANT pg_monitor TO pghero; \
   GRANT CONNECT ON DATABASE sales TO pghero;"
```

Gunakan password yang sama dengan `PGHERO_DB_PASSWORD` di `.env.monitoring`.
Kalau tidak butuh pghero, lewati container itu dan hapus dari monitoring.

### 6.5 Sertifikat dan bulletin

Kalau membawa `caddy_data.tar.gz`, ekstrak **sebelum** Caddy dinyalakan:

```bash
docker volume create deploy_caddy_data
docker run --rm -v deploy_caddy_data:/data -v "$HOME/migrasi":/backup alpine \
  sh -c 'tar -C /data -xzf /backup/caddy_data.tar.gz'
```

Ekstrak bulletin:

```bash
mkdir -p /opt/sales-app/deploy/bulletins
tar -C /opt/sales-app/deploy/bulletins -xzf ~/migrasi/bulletins.tar.gz
```

### 6.6 Nyalakan API dan Caddy

Untuk uji coba, matikan scheduler dulu agar job bulletin tidak berjalan ganda
dengan VPS lama:

```bash
# di .env.production sementara: RUN_SCHEDULER=false
docker compose -p deploy --env-file .env.production -f compose.prod.yaml \
  up -d --build api caddy
docker compose -p deploy --env-file .env.production -f compose.prod.yaml ps
docker compose -p deploy --env-file .env.production -f compose.prod.yaml logs -f api
```

Saat cutover, ubah kembali `RUN_SCHEDULER=true` dan restart API.

Catatan: `compose.prod.yaml` mendefinisikan `wa-worker`. Perintah `up -d` tanpa
nama service akan ikut menyalakannya. Di VPS lama worker ini tidak berjalan dan
tidak ada volume `wa_auth`, jadi kalau belum ingin mengaktifkannya, sebutkan
service secara eksplisit (`up -d db api caddy`). Kalau diaktifkan, sesi WhatsApp
harus dipindahkan atau di-pair ulang lewat QR di log container.

### 6.7 Uji sebelum cutover

Pilihan pengujian, dari yang paling aman:

1. **Subdomain sementara** `new-api.madsalesapp.my.id` → IP VPS baru.
   Daftarkan juga di panel provider baru bila NAT. Set `API_DOMAIN` sementara,
   lalu uji:
   ```bash
   curl -sS https://new-api.madsalesapp.my.id/health
   curl -sSI https://new-api.madsalesapp.my.id/api/v1/products
   ```
2. **`curl --resolve`** ke IP baru, hanya jika sertifikat `api` sudah dibawa:
   ```bash
   curl --resolve api.madsalesapp.my.id:443:<IP-BARU> \
     https://api.madsalesapp.my.id/health
   ```
3. Jangan mengandalkan `http://<IP>` saja; banyak masalah baru muncul saat TLS
   dan Host header ikut diuji.

Yang harus lolos:

- `/health` → `{"status":"healthy"}`.
- `/docs` dan `/openapi.json` → 404 (`ENVIRONMENT=production`).
- Login admin web dan sales web.
- Buat draft order, submit, approve, cek stok dan laporan.
- Preflight CORS dari origin Firebase.
- Upload/download PDF bulletin.
- Jumlah baris tabel sama dengan baseline.
- `docker stats` dan `free -h` masih aman.
- Tidak ada port 5432 yang terbuka dari luar.

---

## 7. Cutover

1. Pastikan TTL DNS sudah 300 detik.
2. Umumkan maintenance window.
3. Hentikan API dan worker di VPS lama:
   ```bash
   docker compose -p deploy --env-file .env.production -f compose.prod.yaml \
     stop api wa-worker
   ```
4. Buat **dump final** dari VPS lama (ulangi langkah dump bagian 5).
5. Transfer dump final ke VPS baru.
6. Restore ulang ke VPS baru. Jangan menghapus schema `public` pada dump ini
   (dump memuat schema Supabase). Gunakan prosedur restore ke database baru lalu
   `ALTER DATABASE ... RENAME` seperti pada bagian 13.3; cara ini atomik dan
   menyisakan salinan database lama untuk rollback.
7. Set `RUN_SCHEDULER=true`, lalu:
   ```bash
   docker compose -p deploy --env-file .env.production -f compose.prod.yaml \
     up -d api caddy
   ```
8. Verifikasi cepat dari VPS baru dan dari jaringan luar.
9. Pindahkan trafik:
   - **NAT/domain forwarding:** ubah target domain di panel provider dari VPS
     lama ke VPS baru. A record tidak perlu diubah bila IP publiknya sama.
   - **IP publik/dedicated baru:** ubah A record `api` ke IP VPS baru **dan**
     daftarkan route domain di panel provider bila ada.
   Jangan mengubah DNS dan domain forwarding sekaligus tanpa tahu mana yang
   benar-benar dipakai.
10. Tunggu propagasi. Verifikasi dari jaringan seluler/luar, bukan hanya dari
    server:
    ```bash
    curl -sS https://api.madsalesapp.my.id/health
    curl -sSI https://api.madsalesapp.my.id/api/v1/products
    ```
11. Setelah yakin, **hentikan API/worker VPS lama** (jangan dibiarkan menulis ke
    database lama). Container database/perangkat lama boleh tetap ada untuk
    rollback, tetapi jangan menerima trafik baru.
12. Pantau log Caddy, API, dan database 1–2 jam pertama.

---

## 8. Verifikasi setelah cutover

- [ ] `/health` 200 dan berisi `{"status":"healthy"}`.
- [ ] Sertifikat TLS diterbitkan untuk `api.madsalesapp.my.id` (Caddy/Let's
      Encrypt, bukan sertifikat provider).
- [ ] HTTP otomatis redirect ke HTTPS.
- [ ] `/docs` dan `/openapi.json` 404.
- [ ] CORS dari `https://admin.madsalesapp.my.id` dan
      `https://sales-order-web.web.app` lolos.
- [ ] Login admin web tidak logout massal (artinya `SECRET_KEY` sama).
- [ ] Login mobile/sales web, buat order, approve, cek stok.
- [ ] Dashboard dan laporan menunjukkan angka yang sama.
- [ ] Upload PDF bulletin berhasil dan link `PUBLIC_BASE_URL` bisa dibuka.
- [ ] `SELECT count(*)` tabel utama sama dengan baseline.
- [ ] Scheduler berjalan (log job expire/reset bulletin).
- [ ] `docker compose ps` semua healthy; `free -h` dan `df -h` aman.
- [ ] `sudo ss -tulpn` tidak menunjukkan 5432 terbuka ke publik.
- [ ] Backup harian pertama berhasil, terenkripsi, dan terkirim offsite.
- [ ] Monitoring eksternal mengirim alert saat API dimatikan (uji).

---

## 9. Rollback

**Sebelum ada write di VPS baru:**

1. Kembalikan target domain forwarding ke VPS lama, dan/atau A record `api` ke
   IP VPS lama, tergantung model yang dipakai.
2. Nyalakan lagi API/worker VPS lama.
3. Data lama masih utuh karena API sudah dihentikan sebelum dump final.

**Setelah ada write di VPS baru:**

Rollback berarti memindahkan data balik:

1. Dump database VPS baru.
2. Restore ke VPS lama.
3. Nyalakan API lama.
4. Kembalikan DNS.

Ini menambah downtime. Lakukan hanya kalau benar-benar perlu. Simpan dump
sebelum dan sesudah rollback.

Jangan menghapus VPS lama, Supabase, atau Railway (jika masih ada) sampai masa
observasi selesai.

---

## 10. Jika VPS baru lebih kecil / berbeda

| Kondisi | Yang harus disesuaikan |
|---|---|
| RAM 2 GB | Turunkan `shared_buffers` ke 256 MB, `effective_cache_size` 768 MB, `maintenance_work_mem` 128 MB; swap 2–4 GB; lewati pghero/dozzle atau jalankan on-demand. |
| RAM 1 GB | Tidak disarankan. Build image dan import Excel besar rawan OOM. |
| OpenVZ/LXC | Hindari untuk produksi. Docker bisa gagal/terbatas, resource overcommit, dan kernel 3.10 sudah tua. Pilih KVM. |
| Uptime 99,2% | Setara ±5,8 jam downtime/bulan. Kurang untuk aplikasi order; cari SLA lebih baik. |
| Disk 20 GB | Cukup untuk data sekarang (7,6 GB terpakai), tetapi build cache + image 2,5 GB + pertumbuhan `imported_sales` perlu dipantau. Jalankan `docker system prune` berkala dan batasi log. |
| ARM64 | Image `postgres:17`, `caddy:2`, `node:22-alpine`, dan wheel Python umumnya tersedia. Tetap uji build dan restore sebelum cutover. |
| NAT/shared IP | Domain harus didaftarkan di panel provider baru, atau pakai Cloudflare Tunnel. Tanpa itu Caddy tidak bisa menerbitkan sertifikat. |
| TLS diterminasi provider | Ubah Caddy menjadi `http://{$API_DOMAIN}` dan pastikan header `X-Forwarded-Proto` diteruskan. |
| Region luar Indonesia | Latensi naik. Ukur dari jaringan sales sebelum memutuskan. |
| Bandwidth berbasis kuota | Pantau egress; API + WhatsApp biasanya kecil, tetapi backup offsite dan upload PDF ikut dihitung. |

---

## 11. Biaya tersembunyi

- VPS lama sebaiknya dibayar **1 bulan lagi** sebagai rollback, jadi ada masa
  overlap dua tagihan.
- IPv4 dedicated sering tidak termasuk harga paket murah.
- Snapshot/backup provider dan object storage untuk backup offsite.
- Domain dan DNS tetap perlu diperpanjang.
- Waktu operasional: audit, provisioning, restore, smoke test, cutover, dan
  monitoring. Perkiraan 6–10 jam aktif, bisa dipecah 2–3 hari.

---

## 12. Checklist ringkas

**Sebelum membayar VPS baru**

- [ ] IPv4 dedicated atau NAT + domain forwarding? (paling kritis)
- [ ] Port 80/443 bisa dibuka.
- [ ] KVM, x86_64, Ubuntu 24.04, minimal 2 vCPU / 4 GB / 40 GB.
- [ ] Harga total + bandwidth + snapshot jelas.
- [ ] DNS `dnama.id` bisa diubah.

**H-1**

- [ ] TTL DNS 300 detik.
- [ ] Backup baru, terenkripsi, diuji restore, disimpan offsite.
- [ ] `.env.production` + `backup.env` + private key `age` di password manager.
- [ ] Baseline row count dicatat.
- [ ] VPS baru sudah di-bootstrap dan image sudah di-build.
- [ ] Subdomain sementara untuk smoke test siap.

**Cutover**

- [ ] Stop API/worker lama.
- [ ] Dump final + transfer + restore.
- [ ] Nyalakan API/Caddy baru, `RUN_SCHEDULER=true`.
- [ ] Smoke test login, order, stok, laporan, bulletin, CORS.
- [ ] Ganti A record `api`.
- [ ] Verifikasi dari jaringan luar.
- [ ] Stop API lama, pantau 1–2 jam.

**Setelah cutover**

- [ ] Bandingkan row count.
- [ ] Backup harian + timer + healthcheck berjalan.
- [ ] Monitoring eksternal aktif.
- [ ] VPS lama disimpan 2–4 minggu sebelum dihapus.
- [ ] Update `docs/status-migrasi-vps.md` dan `README.md`.

---

## 13. Catatan eksekusi (5–6 Desember 2026)

Bagian ini mencatat apa yang benar-benar terjadi, termasuk hal yang tidak ada di
rencana awal.

### 13.1 Kejadian: provider memindahkan disk VPS lama

Antara 21:20–21:26 WITA tanggal 5 Desember, VPS baru berubah menjadi **clone
disk VPS lama** (cold migration oleh provider), bukan lagi hasil bootstrap
manual. Tanda-tandanya:

- Docker daemon ID dan container ID identik dengan VPS lama.
- Image `deploy-api` yang berjalan adalah image lama (dibuat 8 hari sebelumnya).
- File khas VPS lama muncul kembali (`.env.production.bak` 26 Nov, journal lama,
  `/var/backups/sales` berisi dump 6 Nov).
- Journal VPS lama berhenti 21:20, kedua VPS boot 21:26 — pola stop → copy disk
  → start.

Konsekuensi: data, `.env.production`, sertifikat TLS, dan container ikut
terbawa. Hardening dan timer backup yang sempat dipasang hilang dan dipasang
ulang. Karena data dan config justru ikut pindah, clone ini yang dipakai.

Pelajaran: setelah provider melakukan migrasi, **verifikasi identitas mesin**
(`hostname`, `/etc/machine-id`, Docker daemon ID, isi `/home/deploy`) sebelum
melanjutkan, jangan hanya percaya pada "VPS baru sudah jadi".

### 13.2 Identitas VPS baru

| Item | Nilai |
|---|---|
| Hostname | `mad-sales-19213` |
| IP publik | `151.244.239.206` |
| IP internal | `10.10.0.173/22` |
| SSH | `deploy@151.244.239.206:20171` (key only) |
| Spesifikasi | KVM, 2 vCPU, 7,8 GiB RAM, 67 GB disk, Ubuntu 24.04.5 |
| Swap | 2 GB |
| Timezone | Asia/Makassar |

### 13.3 Prosedur refresh database yang dipakai

Restore dengan menghapus schema `public` **tidak aman** untuk dump ini karena
dump memuat schema Supabase (`auth`, `storage`, `realtime`, dll). Prosedur yang
dipakai:

1. `pg_restore` ke database baru `sales_restore`.
2. Verifikasi row count.
3. `ALTER DATABASE sales RENAME TO sales_old_<stamp>`.
4. `ALTER DATABASE sales_restore RENAME TO sales`.
5. Nyalakan API, verifikasi.

Keuntungan: rename atomik, dan database lama tetap ada sebagai salinan rollback
instan. Skrip ada di `/home/deploy/cutover-apply.sh` pada VPS baru.

### 13.4 Cutover final

| Waktu (WITA) | Langkah |
|---|---|
| 05:33 | VPS lama: `RUN_SCHEDULER=false`, API dihentikan (freeze) |
| 05:33 | `pg_dump -Fc` final: `sales-final-20261205T213314Z.dump` (30 MB) |
| 05:33 | SHA256 `2afd78ff…a682c060`, ditransfer ke VPS baru dan diverifikasi |
| 05:33 | VPS baru: restore ke `sales_restore` + rename atomik |
| 05:34 | `RUN_SCHEDULER=true`, API healthy, scheduler start |
| ~06:00 | A record `api` diubah ke `151.244.239.206`, domain didaftarkan di panel |
| 06:03 | Verifikasi eksternal lengkap |

Row count setelah cutover (identik dengan baseline):

| Tabel | Jumlah |
|---|---|
| users | 52 |
| customers | 5.659 |
| orders | 8.463 |
| products | 10.515 |
| order_items | 26.585 |
| imported_sales | 234.419 |
| stok_log | 105.047 |

### 13.5 Verifikasi pasca-cutover

Dari jaringan luar (bukan dari server), via DNS publik:

- `/health` → 200 `{"status":"healthy"}`, TLS verify 0 (Let's Encrypt).
- Login salah → 401 dengan pesan yang benar.
- Login user probe → 200, `/auth/me` 200, `/api/v1/customers` 200, logout 200.
- User probe dihapus, `users` kembali 52.
- CORS preflight dari `https://admin.madsalesapp.my.id` → header benar.
- Endpoint tanpa token → 401.
- Path sensitif (`/.env`, `/backup.sql`, `*.dump`) → 404.

Catatan: hairpin NAT tidak didukung, jadi tes dari dalam VPS ke domain publik
gagal. Gunakan `--resolve api.madsalesapp.my.id:443:127.0.0.1` untuk tes lokal.

### 13.6 Kondisi akhir

- VPS baru: `db`, `api`, `caddy`, `uptime-kuma`, `dozzle`, `pghero` healthy;
  scheduler aktif; backup harian 02:15 WITA aktif (retensi 14 hari).
- Database rollback di VPS baru: `sales_old_20261205t213337z`.
- VPS lama: API **stop**, `RUN_SCHEDULER=false`, database dan monitoring masih
  hidup untuk rollback. Simpan 7 hari, lalu batalkan.
- Alias sementara `new-api` sudah dihapus dari Caddyfile. Record DNS dan entri
  panel `new-api` boleh dihapus.
- TTL `api` masih 3600 (tidak sempat diturunkan), tetapi cutover dilakukan saat
  trafik hampir nol sehingga dampaknya minimal.

### 13.7 Rollback

Selama VPS lama masih ada dan belum ada write berarti di VPS baru:

1. `docker compose -p deploy --env-file .env.production -f compose.prod.yaml up -d api`
   di VPS lama (scheduler tetap `false` bila tidak ingin dobel).
2. Ubah A record `api` kembali ke `217.216.146.21`.
3. Hapus/abaikan domain `api` di panel VPS baru.

Setelah ada write di VPS baru, rollback harus memindahkan data balik (dump VPS
baru → restore VPS lama).

### 13.8 Sisa tugas

- [ ] Ganti password root VPS baru (password lama terekspos di chat).
- [ ] Hapus record DNS dan entri panel `new-api` bila tidak dipakai lagi.
- [ ] Hapus `sales_old_20261205t213337z` setelah masa observasi.
- [ ] Batalkan VPS lama setelah 7 hari.
- [ ] Update `docs/status-migrasi-vps.md`.
