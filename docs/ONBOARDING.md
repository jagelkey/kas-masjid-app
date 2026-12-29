# Onboarding Masjid Baru (±5 menit kerja, tanpa token manual)

Satu masjid = satu project Supabase sendiri. Semua dikerjakan `scripts/client.mjs`
(hanya butuh Node 18+, Flutter, dan Supabase CLI).

## Setup mesin vendor (sekali saja)

1. `cp .env.example .env` lalu isi `SUPABASE_ACCESS_TOKEN` (Supabase → Account → Access Tokens).
   Berkas `.env` di-ignore git; token tidak pernah diketik lagi dan tidak pernah masuk APK.
2. Keystore rilis ada di luar repo; arahkan `android/key.properties` ke sana.
3. `node scripts/client.mjs doctor` — memeriksa alat, token, keystore, data klien,
   dan apakah project tiap klien masih bisa diakses (jalankan sebelum `migrate`).

## Masjid baru

```powershell
node scripts/client.mjs new al-althaf     # buat project + migrasi + edge function + auth
node scripts/client.mjs build al-althaf   # APK arm64 -> dist/al-althaf/
node scripts/client.mjs install al-althaf # pasang ke HP via adb (opsional)
node scripts/client.mjs web al-althaf --deploy  # versi web -> https://al-althaf.vercel.app
```

Bila `new` terputus (jaringan, project belum siap), jalankan perintah yang
sama lagi: setup dilanjutkan tanpa membuat project kedua. Sesudah build, segera
buat admin pertama: **siapa pun yang mendaftar pertama menjadi admin**.

Versi web memakai backend Supabase yang sama dengan APK, jadi pengguna login
dengan akun yang sama. Data offline-nya disimpan di browser (IndexedDB/OPFS).
Nama project Vercel bawaannya sama dengan slug; untuk nama lain, isi
`WEB_PROJECT=<nama>` di `clients/<slug>/client.env`. Perintah ini perlu
`vercel` CLI yang sudah login (`vercel login`). Jalankan ulang perintah yang
sama setiap kali ada versi baru.

Kredensial tersimpan di `clients/<slug>/client.env` (di-ignore git — **cadangkan
folder `clients/` di tempat aman**, password database hanya ada di situ).
Admin pertama dibuat dari layar **Daftarkan Masjid Baru** di app.

## Project sudah dibuat sendiri oleh masjid (akun Supabase lain)

Buat `clients/<slug>/client.env` berisi `SUPABASE_PROJECT_REF`, `SUPABASE_URL`,
`SUPABASE_ANON_KEY` (pakai key `publishable`), `SUPABASE_DB_PASSWORD`,
`SUPABASE_ACCESS_TOKEN` (token akun pemilik project) dan
`SETUP_BELUM_SELESAI=1`, lalu jalankan `node scripts/client.mjs new <slug>`.
Tidak ada project baru yang dibuat; `migrate --all` memakai token klien itu.

## Dua masjid di satu HP

Bawaannya semua klien memakai ID Android yang sama, jadi satu HP hanya memuat
satu. Untuk klien **baru**, isi `APP_ID_SUFFIX=<huruf/angka>` dan
`APP_NAME=<nama di layar utama>` di `clients/<slug>/client.env` sebelum `build`.
Jangan ubah pada klien yang appnya sudah terpasang di HP pengguna: ID baru
dianggap app lain, sehingga pembaruan tidak menimpa yang lama.

## Lupa kata sandi

Aplikasi tidak mengirim email reset. Pengguna diarahkan ke admin/ketua
(**Pengaturan → Pengguna**, ketuk pengguna, isi **Kata sandi baru**). Akun admin
hanya bisa diganti admin lain, atau oleh pemiliknya di **Profil saya** selama
masih masuk di salah satu perangkat.

Bila admin satu-satunya terkunci, vendor yang memulihkan. Pastikan dulu yang
meminta benar pengurus masjid itu (hubungi nomor yang sudah Anda kenal):

```powershell
node scripts/client.mjs reset-password al-althaf admin@contoh.id             # lihat akunnya
node scripts/client.mjs reset-password al-althaf admin@contoh.id --jalankan  # buat sandi sementara
```

Sandi sementara dicetak sekali. Kirim lewat jalur pribadi dan minta pemiliknya
segera menggantinya di **Profil saya**. Perintah ini memakai
`SUPABASE_ACCESS_TOKEN` yang sama dengan perintah lain untuk membaca key admin
project; key itu tidak disimpan.

## Migrasi backend ke semua klien (setelah menambah file di `supabase/migrations/`)

```powershell
node scripts/client.mjs doctor                    # token & project tiap klien sehat?
node scripts/client.mjs migrate --all --dry-run   # lihat dulu
node scripts/client.mjs migrate --all
node scripts/build_full_setup.mjs                  # perbarui supabase/full_setup.sql
```

Token dan password database dibaca otomatis dari `.env` dan `clients/`. Bila
satu klien gagal, klien lain tetap diproses dan yang gagal dirangkum di akhir.

## Rilis pembaruan ke HP klien

```powershell
node scripts/client.mjs build al-althaf
node scripts/client.mjs release al-althaf --jalankan   # lihat docs/PEMBARUAN_OTOMATIS.md
```

## Aturan keamanan

- Hanya `SUPABASE_URL` dan `SUPABASE_ANON_KEY` yang dikompilasi ke APK.
- Service-role key **tidak** disimpan di mana pun: Edge Function `admin-users`
  menerimanya otomatis dari Supabase.
- Tanpa Supabase CLI? Alternatif manual: tempel `supabase/full_setup.sql` di SQL Editor.

## Kebersihan ukuran proyek

Kode sumber hanya beberapa MB. Yang membengkak hanya artefak lokal yang bisa
dibuat ulang (`build/`, `.dart_tool/`, `android/.gradle/`, `dist/`).

| Folder | Isi | Aman dihapus? |
|---|---|---|
| `build/test_cache`, `build/web`, `build/app/outputs` | cache test, salinan hasil build | ya, `clean` |
| `.dart_tool/flutter_build`, intermediates debug/profile | cache per klien/test, sisa `flutter run` | ya, `clean` |
| intermediates rilis, `android/.gradle/` | cache incremental | ya, `clean --all`; build berikutnya lambat |
| `.claude/worktrees/` | salinan kerja sesi Claude | ya, bila bersih: `git worktree remove <folder>` |
| `dist/<slug>/` | APK rilis terbaru tiap klien | simpan |
| `clients/`, `.env`, `android/key.properties`, keystore | kredensial & kunci tanda tangan | **jangan**, cadangkan |

```powershell
node scripts/client.mjs clean         # harian: build tetap cepat
node scripts/client.mjs clean --all   # kosongkan total
```

APK versi terbaru tiap klien tetap disimpan; `build` otomatis menghapus versi
lama.

## Key Supabase (anon → publishable)

Supabase menghapus key `anon`/`service_role` pada awal 2027. `new` sudah
memakai key `publishable` bila `anon` tidak ada. Klien lama **jangan** dimatikan
key legacy-nya sebelum `SUPABASE_ANON_KEY` di `clients/<slug>/client.env` diganti
key publishable, APK + web dibangun ulang, dan semua HP sudah memperbarui.
Sesudah klien baru pertama dibuat, coba tambah satu pengguna dari app untuk
memastikan Edge Function `admin-users` menerima login project tersebut.
