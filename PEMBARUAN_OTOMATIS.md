# Pembaruan APK otomatis

Aplikasi di HP masjid bisa memperbarui dirinya sendiri (sideload, di luar Play
Store). Vendor menerbitkan APK baru dengan satu perintah; HP menampilkan
**"Versi baru X tersedia → Unduh & pasang"** di Pengaturan, lengkap dengan
**versi minimum per modul**.

```
Laptop vendor ──terbit_update.mjs──▶ repo APK PUBLIK di GitHub
                                      rilis  klien-<ref project Supabase>
                                        ├─ masjid-<ref>-v1.0.5-2010.apk
                                        └─ update.json  (versi, url, sha256, catatan,
                                                         min_version_code, module_min)
HP masjid ◀── dibuka / tiap jam: ambil update.json → lebih baru? → kartu "Versi baru"
          └─ Unduh & pasang → DownloadManager Android (latar belakang) → cek SHA-256
             → penginstal Android → data tetap utuh
```

Tiap masjid punya project Supabase sendiri dan APK sendiri, jadi tiap masjid
punya rilis sendiri (`klien-<ref>`). `<ref>` = bagian pertama host
`SUPABASE_URL` (mis. `dtruttjnezblhotkjfxm`).

## Unduhan di latar belakang

Unduhan dijalankan **DownloadManager Android**, bukan oleh dialog. Menutup
dialog, meminimize aplikasi, atau mematikan layar **tidak** membatalkan
unduhan; saat jaringan putus DownloadManager melanjutkan sendiri. Status
disimpan di `UpdateCubit` (hidup selama aplikasi hidup), jadi kartu di
Pengaturan dan dialog selalu menampilkan kemajuan terkini. Bila unduhan selesai
saat aplikasi di latar belakang, penginstal dibuka begitu aplikasi kembali ke
layar (Android melarang aplikasi latar belakang membuka Activity). Unduhan yang
gagal diulang otomatis (5 dtk → 20 dtk → 1 mnt → 3 mnt), hanya sesudah
pengguna mengetuk **Unduh & pasang**.

## Penyiapan sekali

1. Buat repo GitHub **publik** khusus APK (mis. `pemilik/masjid-apk`) dan
   centang "Add a README" (GitHub menolak membuat rilis di repo kosong). Harus
   publik karena HP mengunduh tanpa login. APK berisi URL & kunci *anon*
   Supabase (memang dirancang publik dan dilindungi RLS) — tidak boleh berisi
   kunci `service_role`; skrip memindai dan menolak menerbitkan bila ada.
2. Buat token GitHub (fine-grained, hanya repo APK itu, izin **Contents:
   Read and write**). Token tidak disimpan di berkas/git — hanya diset di sesi
   terminal saat menerbitkan.
3. Isi `UPDATE_REPO=pemilik/masjid-apk` di `.env` (lihat `.env.example`);
   `build_and_install.*` meneruskannya sebagai `--dart-define=UPDATE_REPO`.
   Kosong = fitur nonaktif (baris "Versi aplikasi" tetap tampil).
4. **Pasang manual sekali** APK pertama yang punya fitur ini di tiap HP. Setelah
   itu pembaruan otomatis. Keystore rilis dan `applicationId` harus tetap sama
   (Android menolak pembaruan yang ditandatangani kunci lain).

## Menerbitkan versi baru

```powershell
# 1. Naikkan angka build di pubspec.yaml (mis. 1.0.5+2010) — versionCode HARUS naik.
# 2. Bangun APK untuk masjid itu (membaca .env: SUPABASE_URL, SUPABASE_ANON_KEY, UPDATE_REPO).
#    WAJIB --split-per-abi, sama dengan build_and_install: APK arm64 punya
#    versionCode 2000+build, universal hanya build. HP yang terpasang arm64
#    tidak akan pernah ditawari (dan Android menolak) APK universal.
flutter build apk --split-per-abi --release --dart-define=SUPABASE_URL=... --dart-define=SUPABASE_ANON_KEY=... --dart-define=UPDATE_REPO=pemilik/masjid-apk
# 3. Uji coba (tidak mengunggah apa pun)
node scripts/terbit_update.mjs --catatan "Perbaikan sinkron"
# 4. Terbitkan
$env:GITHUB_TOKEN = Read-Host "Token GitHub"      # hanya di sesi ini
node scripts/terbit_update.mjs --catatan "Perbaikan sinkron" --jalankan
```

Opsi: `--klien <ref>`, `--repo <o/n>`, `--apk <berkas>`,
`--min-versi <build>` (di bawahnya "Pembaruan wajib"),
`--min-modul qurban=1.0.5+2010,kas=1.0.4+2005` (modul: `kas`, `kegiatan`,
`qurban`, `pengguna`, `sinkron`), `--tarik` (hapus tawaran).

> `flutter build apk --split-per-abi` mengubah versionCode menjadi
> `abi×1000 + build` (arm64 = +2000). Skrip mendeteksinya dari nama berkas dan
> menyesuaikan `version_code` dan minimum agar sebanding dengan versi yang
> terpasang. Menerbitkan APK universal (`app-release.apk`) lebih sederhana.

Skrip: membaca versi dari `pubspec.yaml`, menghitung SHA-256, memindai rahasia,
mengunggah APK lalu `update.json` (tawaran tidak pernah menunjuk berkas yang
belum ada), menghapus APK lama klien itu, lalu memverifikasi tautan publiknya.
Rilis ke satu masjid dulu (canary) sebelum masjid lain: cukup bangun & terbitkan
per klien.

## Di HP

- Pengaturan → **Aplikasi**: kartu "Versi baru X tersedia" (atau "Pembaruan
  wajib" bila di bawah `--min-versi` / `--min-modul`), baris "Versi aplikasi"
  untuk memeriksa manual. Snackbar muncul sekali per sesi.
- Pertama kali Android meminta izin **"Instal aplikasi tak dikenal"** untuk
  aplikasi ini: aktifkan, kembali, ketuk **Pasang lagi** (tidak mengunduh ulang).
- **Google Play Protect** bisa menampilkan "Pemindaian aplikasi disarankan"
  (normal untuk APK di luar Play Store): pilih *Pindai aplikasi* lalu instal.
- "Wajib" bersifat peringatan, tidak mengunci aplikasi (agar bendahara tetap
  bisa menyinkronkan data).

## Batasan & jebakan

| Gejala | Penyebab / perbaikan |
|---|---|
| Versi lama tak pernah ditawari | APK lama belum punya fitur ini → pasang manual sekali |
| "App not installed" saat memasang | keystore/applicationId beda, atau `versionCode` tidak naik |
| Kartu tidak muncul | `UPDATE_REPO` kosong saat build, atau rilis `klien-<ref>` belum ada (HTTP 404 = tidak ada tawaran) |
| Unduhan mati dengan HTTP 5xx | gangguan GitHub; diulang otomatis, lalu ketuk **Ulangi unduhan** |
| `update.json` baru belum terbaca | cache CDN GitHub beberapa menit; ketuk "Versi aplikasi" untuk memeriksa lagi |
