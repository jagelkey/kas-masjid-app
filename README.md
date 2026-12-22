# App Masjid

Aplikasi Flutter offline-first untuk manajemen kas dan operasional masjid.

## Fitur Utama

- Dashboard saldo kas, pemasukan, pengeluaran, transaksi terbaru, dan kategori pengeluaran terbesar bulan ini.
- Transaksi kas masuk/keluar dengan bukti foto, filter tanggal/tipe/kategori, dan export PDF.
- Iuran Qurban: paket cicilan 250k/275k/custom, peserta jamaah, cicilan fleksibel 10 bulan, progress, dan laporan PDF.
- Jadwal kegiatan masjid dengan role permission.
- Profil masjid dan logo.
- Manajemen pengguna berbasis role: admin, ketua, bendahara, sekretaris, viewer.
- Audit log lokal dan sinkronisasi.
- Sync Center untuk melihat antrean data offline yang belum terkirim.
- Mode offline dengan credential lokal dan sinkronisasi saat online.

## Menjalankan App

Konfigurasi Supabase **wajib lewat `--dart-define`** (`Env` memakai
`String.fromEnvironment`; `.env` tidak dibaca app). Cara termudah: pakai
`scripts/client.mjs`, yang mengisi nilai itu dari `clients/<slug>/client.env`.

```bash
flutter pub get
flutter run --dart-define=SUPABASE_URL=https://xxx.supabase.co --dart-define=SUPABASE_ANON_KEY=...

node scripts/client.mjs build <slug>     # APK rilis -> dist/<slug>/
node scripts/client.mjs web <slug> --deploy  # versi web -> https://<slug>.vercel.app
```

Build tanpa kedua nilai itu menghasilkan app offline-penuh tanpa backend;
`client.mjs` menolak build bila salah satunya kosong. Hanya `SUPABASE_URL` dan
`SUPABASE_ANON_KEY` yang boleh masuk APK — operasi admin user berjalan lewat
Edge Function `admin-users`.

## Klien & Backend Supabase

Satu masjid = satu project Supabase. Panduan lengkap (buat project, migrasi,
deploy function, build, rilis): **[docs/ONBOARDING.md](docs/ONBOARDING.md)**.

```bash
node scripts/client.mjs doctor                # cek mesin siap onboarding
node scripts/client.mjs new <slug>            # masjid baru, otomatis penuh
node scripts/client.mjs migrate --all         # dorong migrasi ke semua klien
node scripts/client.mjs clean                 # hapus cache build & APK versi lama
```

Skema ada di `supabase/migrations/` (sumber kebenaran);
`supabase/full_setup.sql` dibangkitkan darinya (`node scripts/build_full_setup.mjs`)
untuk instalasi manual lewat SQL Editor.

## Struktur

```
lib/            kode Flutter (data / domain / presentation)
supabase/       migrations, edge function, full_setup.sql, skrip SQL perawatan
scripts/        client.mjs (onboarding/build), terbit_update.mjs, build_full_setup.mjs
docs/           panduan onboarding & pembaruan otomatis
clients/ dist/  lokal saja, di-ignore git (kredensial & APK)
```

## Validasi

```bash
flutter analyze
flutter test
```

Remote integration test dilewati secara default. Untuk menjalankannya, berikan
**kedua** set konfigurasi: pasangan `TEST_*` (yang dipakai test untuk login) dan
pasangan `SUPABASE_URL`/`SUPABASE_ANON_KEY` app-level (karena `SyncService`
menolak jalan kecuali `Env.hasValidConfig` bernilai true — dan `Env` membaca
define non-`TEST_`). Umumnya keduanya menunjuk project yang sama:

```bash
flutter test test/full_integration_test.dart \
  --dart-define=SUPABASE_URL=https://your-project-url.supabase.co \
  --dart-define=SUPABASE_ANON_KEY=your-anon-key \
  --dart-define=TEST_SUPABASE_URL=https://your-project-url.supabase.co \
  --dart-define=TEST_SUPABASE_ANON_KEY=your-anon-key \
  --dart-define=TEST_SUPABASE_EMAIL=test-user@example.com \
  --dart-define=TEST_SUPABASE_PASSWORD=test-password
```

Kalau hanya pasangan `TEST_*` yang diberikan, test akan **dilewati dengan pesan
jelas** (bukan gagal membingungkan di tengah jalan).

### Audit integrasi backend menyeluruh

`test/full_backend_integration_test.dart` membuktikan **setiap entitas**
(transaksi, kegiatan, paket/peserta/pembayaran Qurban, profil masjid, bukti foto
di Storage, audit log) benar-benar round-trip: dibuat lewat repository asli →
push → terverifikasi di server → ditarik ulang di "device" kedua. Jalankan dengan
enam `--dart-define` yang sama seperti di atas, hanya ganti nama file test-nya.
Test ini membuat baris ber-marker unik dan menghapusnya sendiri; ia tidak pernah
mengubah data asli (profil masjid diuji dengan update nilai-sama). Satu-satunya
sisa yang mungkin tertinggal adalah beberapa baris `audit_logs` — tabel itu
sengaja append-only (tanpa policy DELETE), jadi bersihkan lewat akses DB bila
perlu: `delete from audit_logs where description like '%BACKEND_AUDIT_%';`.
