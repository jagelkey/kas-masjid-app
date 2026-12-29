// ============================================================================
//  client.mjs — satu pintu untuk semua pekerjaan per-masjid (klien).
//
//  Tanpa dependensi npm. Token Supabase TIDAK perlu diketik: dibaca otomatis
//  dari SUPABASE_ACCESS_TOKEN (env OS) atau dari `.env` di akar repo (berkas
//  itu di-ignore git). Cukup isi sekali per mesin.
//
//  Klien yang projectnya milik akun Supabase lain: isi SUPABASE_ACCESS_TOKEN di
//  clients/<slug>/client.env; token itu dipakai khusus untuk klien tersebut.
//
//    node scripts/client.mjs doctor             periksa mesin, token, dan project tiap klien
//    node scripts/client.mjs new <slug> [--region ap-southeast-1] [--dry-run]
//        Buat project Supabase baru, terapkan semua migrasi, deploy Edge
//        Function, matikan "confirm email", simpan kredensial ke
//        clients/<slug>/client.env. Satu perintah, tanpa klik dashboard.
//        Bila terputus di tengah jalan, jalankan ulang: setup dilanjutkan.
//    node scripts/client.mjs migrate <slug|--all> [--dry-run]
//        Dorong migrasi + Edge Function terbaru ke satu / semua klien.
//    node scripts/client.mjs build <slug> [--all-abi]
//        APK rilis (arm64 secara bawaan) -> dist/<slug>/. Supabase URL + anon
//        key di-bake lewat --dart-define dari clients/<slug>/client.env.
//    node scripts/client.mjs web <slug> [--deploy]
//        Versi web -> dist/<slug>/web/. Dengan --deploy: terbitkan ke Vercel
//        sebagai project WEB_PROJECT (bawaan: <slug>) -> https://<slug>.vercel.app
//    node scripts/client.mjs install <slug>     pasang APK ke HP via adb
//    node scripts/client.mjs release <slug> [opsi terbit_update] --jalankan
//        Terbitkan APK ke pembaruan otomatis (lihat docs/PEMBARUAN_OTOMATIS.md)
//    node scripts/client.mjs list               daftar klien
//    node scripts/client.mjs reset-password <slug> <email> [--jalankan]
//        Pulihkan akun yang lupa sandi (mis. admin satu-satunya). Tanpa
//        --jalankan hanya menampilkan akunnya; dengan --jalankan membuat sandi
//        sementara baru dan mencetaknya sekali.
//    node scripts/client.mjs clean              hapus sampah build & APK lama (build tetap cepat)
//    node scripts/client.mjs clean --all        + cache Gradle/Flutter (build berikutnya lambat)
//
//  Hanya SUPABASE_URL + SUPABASE_ANON_KEY yang boleh masuk APK. Password DB
//  dan access token tetap di mesin ini.
// ============================================================================
import { spawnSync } from "node:child_process";
import { createHash, randomInt } from "node:crypto";
import {
  copyFileSync, cpSync, existsSync, rmSync, mkdirSync, readdirSync, readFileSync, writeFileSync,
} from "node:fs";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const akar = join(dirname(fileURLToPath(import.meta.url)), "..");
const dirKlien = join(akar, "clients");
const dirDist = join(akar, "dist");
process.noDeprecation = true; // DEP0190: argumen sudah di-quote manual di jalankan()
const WIN = process.platform === "win32";

// ---------- fungsi murni (diuji di scripts/test/client.test.mjs) ----------

export function parseEnv(teks) {
  const hasil = {};
  for (const baris of teks.split(/\r?\n/)) {
    const m = baris.match(/^\s*([A-Z0-9_]+)\s*=\s*(.*?)\s*$/);
    if (m) hasil[m[1]] = m[2].replace(/^["']|["']$/g, "");
  }
  return hasil;
}

export function formatEnv(obj) {
  return Object.entries(obj).map(([k, v]) => `${k}=${v}`).join("\n") + "\n";
}

export function validSlug(s) {
  return typeof s === "string" && /^[a-z0-9]+(-[a-z0-9]+)*$/.test(s) && s.length <= 40;
}

export function genPassword(panjang = 28) {
  const abjad = "ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789";
  let p = "";
  for (let i = 0; i < panjang; i++) p += abjad[randomInt(abjad.length)];
  return p;
}

/** Token klien (project di akun Supabase lain) mengalahkan token vendor. */
export function tokenKlien(klien, global) {
  return klien?.SUPABASE_ACCESS_TOKEN || global?.SUPABASE_ACCESS_TOKEN || null;
}

/** `supabase projects create -o json` -> ref (20 huruf kecil). */
export function refDariOutput(teks) {
  try {
    const j = JSON.parse(teks);
    const v = j?.ref ?? j?.id;
    if (typeof v === "string" && /^[a-z]{20}$/.test(v)) return v;
  } catch { /* bukan JSON murni */ }
  const m = teks.match(/\b([a-z]{20})\b/);
  return m ? m[1] : null;
}

/** Key publik untuk app: `anon` lama, atau `sb_publishable_` (Supabase menghapus
 *  anon di awal 2027 dan project baru bisa tidak memilikinya). Tidak pernah
 *  mengembalikan key rahasia. */
export function anonKeyDari(daftar) {
  const l = Array.isArray(daftar) ? daftar : [];
  const k = l.find((x) => x?.name === "anon" && x?.api_key)
    ?? l.find((x) => x?.type === "publishable" && x?.api_key?.startsWith("sb_publishable_"));
  return k ? k.api_key : null;
}

/** Key rahasia untuk Auth Admin API, dari Management API dengan reveal=true.
 *  Dipakai sekali di mesin vendor; tidak pernah disimpan atau dicetak. */
export function kunciAdminDari(daftar) {
  const l = Array.isArray(daftar) ? daftar : [];
  const k = l.find((x) => x?.type === "secret" && x?.api_key?.startsWith("sb_secret_"))
    ?? l.find((x) => x?.name === "service_role" && x?.api_key);
  return k ? k.api_key : null;
}

export function dartDefines(env) {
  for (const k of ["SUPABASE_URL", "SUPABASE_ANON_KEY"]) {
    if (!env[k]) throw new Error(`${k} kosong di client.env — jalankan "new" / periksa berkasnya.`);
  }
  const d = [`--dart-define=SUPABASE_URL=${env.SUPABASE_URL}`, `--dart-define=SUPABASE_ANON_KEY=${env.SUPABASE_ANON_KEY}`];
  if (env.UPDATE_REPO) d.push(`--dart-define=UPDATE_REPO=${env.UPDATE_REPO}`);
  return d;
}

/** APP_ID_SUFFIX / APP_NAME di client.env -> properti Gradle untuk `flutter build`. */
export function gradleArgs(klien) {
  const args = [];
  if (klien.APP_ID_SUFFIX) {
    if (!/^[a-z][a-z0-9_]*$/.test(klien.APP_ID_SUFFIX)) throw new Error(`APP_ID_SUFFIX tidak valid: "${klien.APP_ID_SUFFIX}" (huruf kecil, angka, _).`);
    args.push(`--android-project-arg=appIdSuffix=${klien.APP_ID_SUFFIX}`);
  }
  if (klien.APP_NAME) args.push(`--android-project-arg=appName=${klien.APP_NAME}`);
  return args;
}

/** Argumen yang aman dicetak: tanpa nilai --db-password dan tanpa dart-define. */
export function argsAman(args) {
  return args
    .map((a, i) => (args[i - 1] === "--db-password" ? "***" : a))
    .filter((a) => !a.startsWith("--dart-define"));
}

const POLA_APK = /^masjid-(.+)-(\d+)\.(\d+)\.(\d+)_(\d+)-(armeabi-v7a|arm64-v8a|x86_64)\.apk$/;

/** APK milik [slug] untuk satu ABI, urut dari versi terlama ke terbaru (angka, bukan abjad). */
export function urutApk(daftar, slug, abi = "arm64-v8a") {
  return daftar
    .map((nama) => ({ nama, m: nama.match(POLA_APK) }))
    .filter(({ m }) => m && m[1] === slug && m[6] === abi)
    .sort((a, b) => {
      for (const i of [2, 3, 4, 5]) if (a.m[i] !== b.m[i]) return Number(a.m[i]) - Number(b.m[i]);
      return 0;
    })
    .map(({ nama }) => nama);
}

/** Semua APK [slug] kecuali versi terbaru per ABI. */
export function apkLama(daftar, slug) {
  return ["armeabi-v7a", "arm64-v8a", "x86_64"].flatMap((abi) => urutApk(daftar, slug, abi).slice(0, -1));
}

/** `storeFile` dari isi android/key.properties (escape Java properties dibuka). */
export function storeFileDari(teks) {
  const m = teks.match(/^\s*storeFile\s*[=:]\s*(.+?)\s*$/m);
  return m ? m[1].replace(/\\(.)/g, "$1") : null;
}

export function parseArgs(argv) {
  const pos = [], opt = {};
  const nilai = new Set(["region", "org", "nama"]);
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a.startsWith("--")) {
      const k = a.slice(2);
      if (nilai.has(k)) opt[k] = argv[++i]; else opt[k] = true;
    } else pos.push(a);
  }
  return { pos, opt };
}

// ---------- util I/O ----------

const log = (...a) => console.log(...a);
const gagal = (m) => { throw new Error(m); };

function envGlobal() {
  const f = join(akar, ".env");
  return { ...(existsSync(f) ? parseEnv(readFileSync(f, "utf8")) : {}), ...process.env };
}

function berkasKlien(slug) { return join(dirKlien, slug, "client.env"); }

function bacaKlien(slug) {
  if (!validSlug(slug)) gagal(`Slug klien tidak valid: "${slug}" (huruf kecil, angka, tanda -).`);
  const f = berkasKlien(slug);
  if (!existsSync(f)) gagal(`Klien "${slug}" belum ada. Jalankan: node scripts/client.mjs new ${slug}`);
  return parseEnv(readFileSync(f, "utf8"));
}

function simpanKlien(slug, obj) {
  mkdirSync(join(dirKlien, slug), { recursive: true });
  writeFileSync(berkasKlien(slug), formatEnv(obj));
}

function daftarKlien() {
  return existsSync(dirKlien)
    ? readdirSync(dirKlien, { withFileTypes: true })
        .filter((d) => d.isDirectory() && existsSync(berkasKlien(d.name))).map((d) => d.name).sort()
    : [];
}

const kutip = (a) => (WIN && /[\s"]/.test(a) ? `"${a.replace(/"/g, '\\"')}"` : a);

function jalankan(cmd, args, { env = {}, tangkap = false, boleh_gagal = false } = {}) {
  const r = spawnSync(WIN ? kutip(cmd) : cmd, WIN ? args.map(kutip) : args, {
    cwd: akar, shell: WIN, encoding: "utf8",
    env: { ...process.env, ...env },
    stdio: tangkap ? ["ignore", "pipe", "pipe"] : "inherit",
  });
  if (r.status !== 0 && !boleh_gagal) {
    gagal(`Perintah gagal (${r.status}): ${cmd} ${argsAman(args).join(" ")}\n${tangkap ? r.stderr : ""}`);
  }
  return r;
}

function cekAlat(...alat) {
  for (const a of alat) {
    const r = spawnSync(WIN ? "where" : "which", [a], { stdio: "ignore", shell: WIN });
    if (r.status !== 0) gagal(`"${a}" tidak ditemukan di PATH.`);
  }
}

function versiPubspec() {
  return (readFileSync(join(akar, "pubspec.yaml"), "utf8").match(/^version:\s*(\S+)/m) ?? [])[1] ?? "0";
}

/** null bila keystore rilis siap; selain itu penjelasan masalahnya. */
function masalahKeystore() {
  const f = join(akar, "android", "key.properties");
  if (!existsSync(f)) return "android/key.properties tidak ada — APK rilis tidak akan ditandatangani.";
  const store = storeFileDari(readFileSync(f, "utf8"));
  if (!store) return "storeFile tidak ada di android/key.properties.";
  // Gradle menyelesaikan path relatif dari android/app.
  return existsSync(resolve(akar, "android", "app", store)) ? null : `Keystore tidak ditemukan: ${store}`;
}

const isiFolder = (dir) => (existsSync(dir) ? readdirSync(dir) : []);

function hapusApkLama(slug) {
  const dir = join(dirDist, slug);
  for (const f of apkLama(isiFolder(dir), slug)) {
    rmSync(join(dir, f), { force: true });
    log(`APK lama dihapus: dist/${slug}/${f}`);
  }
}

/** APK arm64 terbaru milik klien; harus sama versinya dengan pubspec bila [cocokPubspec]. */
function apkKlien(slug, { cocokPubspec = false } = {}) {
  const apk = urutApk(isiFolder(join(dirDist, slug)), slug).pop();
  if (!apk) gagal(`Belum ada APK untuk ${slug}. Jalankan: node scripts/client.mjs build ${slug}`);
  if (cocokPubspec && !apk.includes(`-${versiPubspec().replace("+", "_")}-`)) {
    gagal(`APK terbaru (${apk}) tidak sama dengan versi pubspec ${versiPubspec()}. Jalankan "build ${slug}" dulu.`);
  }
  return join(dirDist, slug, apk);
}

function klienSiap(slug) {
  const k = bacaKlien(slug);
  if (k.SETUP_BELUM_SELESAI) gagal(`Setup "${slug}" belum selesai. Lanjutkan: node scripts/client.mjs new ${slug}`);
  return k;
}

// ---------- perintah ----------

async function apiSupabase(token, method, path, body) {
  const res = await fetch(`https://api.supabase.com/v1${path}`, {
    method,
    headers: { Authorization: `Bearer ${token}`, "Content-Type": "application/json" },
    body: body ? JSON.stringify(body) : undefined,
  });
  if (!res.ok) gagal(`Supabase API ${method} ${path} -> ${res.status}: ${(await res.text()).slice(0, 300)}`);
  return res.status === 204 ? null : res.json().catch(() => null);
}

function migrasi(slug, { dry = false } = {}) {
  const k = bacaKlien(slug);
  const ref = k.SUPABASE_PROJECT_REF || gagal(`SUPABASE_PROJECT_REF kosong untuk ${slug}`);
  const pw = k.SUPABASE_DB_PASSWORD || gagal(`SUPABASE_DB_PASSWORD kosong untuk ${slug}`);
  const token = tokenKlien(k, envGlobal());
  const env = { SUPABASE_DB_PASSWORD: pw, ...(token ? { SUPABASE_ACCESS_TOKEN: token } : {}) };
  log(`\n== ${slug} (${ref}) ==`);
  jalankan("supabase", ["link", "--project-ref", ref, "--yes"], { env });
  jalankan("supabase", ["db", "push", "--include-all", "--yes", ...(dry ? ["--dry-run"] : [])], { env });
  if (!dry) jalankan("supabase", ["functions", "deploy", "admin-users", "--project-ref", ref], { env });
}

/** Cari akun [email] dan, bila [jalankan], ganti sandinya dengan [sandi]. */
export async function pulihkanAkun({ url, key, email, jalankan = false, sandi = genPassword(12), ambil = fetch }) {
  // Key lama berupa JWT dan dibaca dari Authorization; key sb_secret_ bukan
  // JWT dan hanya boleh di apikey.
  const headers = {
    apikey: key,
    "Content-Type": "application/json",
    ...(key.startsWith("sb_") ? {} : { Authorization: `Bearer ${key}` }),
  };
  const panggil = async (method, path, body) => {
    const res = await ambil(`${url}${path}`, { method, headers, body: body ? JSON.stringify(body) : undefined });
    if (!res.ok) gagal(`${method} ${path.split("?")[0]} -> ${res.status}: ${(await res.text()).slice(0, 300)}`);
    return res.json();
  };

  const dicari = email.trim().toLowerCase();
  let akun = null;
  for (let page = 1; !akun; page++) {
    const { users = [] } = await panggil("GET", `/auth/v1/admin/users?page=${page}&per_page=200`);
    if (!users.length) gagal(`Tidak ada akun dengan email ${dicari} di project ini.`);
    akun = users.find((u) => u.email?.toLowerCase() === dicari) ?? null;
  }
  const [profil] = await panggil("GET", `/rest/v1/profiles?id=eq.${akun.id}&select=full_name,role`);
  if (jalankan) await panggil("PUT", `/auth/v1/admin/users/${akun.id}`, { password: sandi });
  return { email: akun.email, profil: profil ?? null, sandi: jalankan ? sandi : null };
}

async function resetSandi(slug, email, opt) {
  if (!email?.includes("@")) gagal("Pakai: reset-password <slug> <email> [--jalankan]");
  const k = klienSiap(slug);
  const token = tokenKlien(k, envGlobal()) ?? gagal("SUPABASE_ACCESS_TOKEN tidak ditemukan (isi di .env).");
  const keys = await apiSupabase(token, "GET", `/projects/${k.SUPABASE_PROJECT_REF}/api-keys?reveal=true`);
  const key = kunciAdminDari(keys) ?? gagal("Key admin project tidak bisa dibaca dengan token ini.");
  const hasil = await pulihkanAkun({ url: k.SUPABASE_URL, key, email, jalankan: !!opt.jalankan });
  log(`Klien ${slug}: ${hasil.profil?.full_name ?? "(tanpa profil)"} <${hasil.email}>, peran ${hasil.profil?.role ?? "-"}`);
  if (!hasil.sandi) return log("Belum ada yang diubah. Tambahkan --jalankan untuk membuat sandi sementara.");
  log(`Sandi sementara: ${hasil.sandi}\nKirim lewat jalur pribadi, lalu minta pemiliknya menggantinya di Pengaturan -> Profil saya.`);
}

async function klienBaru(slug, opt) {
  if (!validSlug(slug)) gagal("Pakai: node scripts/client.mjs new <slug>   (slug: huruf kecil/angka/-, mis. al-althaf)");
  const lama = existsSync(berkasKlien(slug)) ? bacaKlien(slug) : null;
  if (lama && !lama.SETUP_BELUM_SELESAI) gagal(`Klien "${slug}" sudah ada (clients/${slug}/client.env).`);
  const g = envGlobal();
  const token = tokenKlien(lama, g);
  const region = opt.region ?? g.SUPABASE_REGION ?? "ap-southeast-1";
  const nama = `app-kasi-masjid-${slug}`;
  if (opt["dry-run"]) {
    log(`[uji coba] akan ${lama ? "melanjutkan setup" : "membuat project"} "${nama}" region ${region}; token ${token ? "ada" : "TIDAK ADA (isi SUPABASE_ACCESS_TOKEN di .env)"}.`);
    log("[uji coba] lalu: tunggu siap -> link -> db push -> deploy admin-users -> confirm-email off -> simpan clients/" + slug + "/client.env");
    return;
  }
  if (!token) gagal("SUPABASE_ACCESS_TOKEN tidak ditemukan. Isi sekali di .env (lihat .env.example); tidak perlu diketik lagi.");
  cekAlat("supabase");
  const env = { SUPABASE_ACCESS_TOKEN: token };

  // Password DB disimpan SEBELUM project dibuat, supaya tidak pernah hilang.
  const data = { ...lama, SUPABASE_DB_PASSWORD: lama?.SUPABASE_DB_PASSWORD || genPassword(), SETUP_BELUM_SELESAI: "1" };

  if (!data.SUPABASE_PROJECT_REF) {
    let org = opt.org ?? g.SUPABASE_ORG_ID;
    if (!org) {
      const r = jalankan("supabase", ["orgs", "list", "-o", "json"], { env, tangkap: true });
      const orgs = JSON.parse(r.stdout || "[]");
      if (orgs.length !== 1) gagal(`Ada ${orgs.length} organisasi; isi SUPABASE_ORG_ID di .env atau pakai --org <id>.`);
      org = orgs[0].id;
    }
    simpanKlien(slug, data);
    log(`Membuat project ${nama} (${region}) ...`);
    const r = jalankan("supabase", ["projects", "create", nama, "--org-id", org, "--db-password", data.SUPABASE_DB_PASSWORD, "--region", region, "-o", "json"], { env, tangkap: true });
    const refBaru = refDariOutput(r.stdout) ?? gagal(`Tidak bisa membaca ref project. Cek dashboard; bila project sudah ada, isi SUPABASE_PROJECT_REF di clients/${slug}/client.env lalu ulangi.\n${r.stdout}`);
    Object.assign(data, { SUPABASE_PROJECT_REF: refBaru });
  }
  const ref = data.SUPABASE_PROJECT_REF;
  data.SUPABASE_URL ||= `https://${ref}.supabase.co`;
  simpanKlien(slug, data);
  log(`Project ${ref}; kredensial disimpan di clients/${slug}/client.env`);

  if (!data.SUPABASE_ANON_KEY) {
    log("Menunggu project siap (bisa 1–3 menit) ...");
    for (let i = 0; i < 40 && !data.SUPABASE_ANON_KEY; i++) {
      await new Promise((s) => setTimeout(s, 8000));
      const k = jalankan("supabase", ["projects", "api-keys", "--project-ref", ref, "-o", "json"], { env, tangkap: true, boleh_gagal: true });
      if (k.status === 0) { try { const a = anonKeyDari(JSON.parse(k.stdout)); if (a) data.SUPABASE_ANON_KEY = a; } catch { /* belum siap */ } }
    }
    if (!data.SUPABASE_ANON_KEY) gagal(`Project ${ref} belum siap. Ulangi nanti: node scripts/client.mjs new ${slug}`);
    simpanKlien(slug, data);
  }

  // Database baru butuh beberapa detik sebelum menerima koneksi.
  let ok = false;
  for (let i = 0; i < 6 && !ok; i++) {
    try { migrasi(slug); ok = true; } catch (e) { if (i === 5) throw e; log("Database belum siap, coba lagi ..."); await new Promise((s) => setTimeout(s, 15000)); }
  }

  try {
    await apiSupabase(token, "PATCH", `/projects/${ref}/config/auth`, { mailer_autoconfirm: true });
    log("Auth: konfirmasi email dimatikan.");
  } catch (e) {
    gagal(`Gagal mematikan "Confirm email" (${e.message}). Ulangi: node scripts/client.mjs new ${slug}`);
  }
  delete data.SETUP_BELUM_SELESAI;
  simpanKlien(slug, data);
  log(`\nSelesai. Berikutnya:\n  node scripts/client.mjs build ${slug}\n  lalu SEGERA buka app -> "Daftarkan Masjid Baru" untuk membuat admin pertama\n  (siapa pun yang mendaftar pertama menjadi admin).`);
}

function bangun(slug, opt) {
  const k = klienSiap(slug);
  const defines = dartDefines({ UPDATE_REPO: envGlobal().UPDATE_REPO, ...k });
  cekAlat("flutter");
  const masalah = masalahKeystore();
  if (masalah) gagal(masalah);
  // Flutter tidak membersihkan folder keluaran: APK sisa build klien LAIN bisa
  // ikut tersalin ke dist/<slug>/ dengan backend yang salah. Hapus dulu.
  for (const d of ["flutter-apk", "apk"]) rmSync(join(akar, "build", "app", "outputs", d), { recursive: true, force: true });
  if (!existsSync(join(akar, ".dart_tool", "package_config.json"))) jalankan("flutter", ["pub", "get"]);
  const abi = opt["all-abi"] ? [] : ["--target-platform", "android-arm64"];
  jalankan("flutter", ["build", "apk", "--release", "--split-per-abi", ...abi, ...defines, ...gradleArgs(k)]);
  const keluar = join(akar, "build", "app", "outputs", "flutter-apk");
  const versi = versiPubspec();
  const tujuan = join(dirDist, slug);
  mkdirSync(tujuan, { recursive: true });
  for (const f of readdirSync(keluar).filter((n) => /^app-.*-release\.apk$/.test(n))) {
    const nama = `masjid-${slug}-${versi.replace("+", "_")}-${f.replace(/^app-|-release\.apk$/g, "")}.apk`;
    copyFileSync(join(keluar, f), join(tujuan, nama));
    const sha = createHash("sha256").update(readFileSync(join(tujuan, nama))).digest("hex");
    log(`dist/${slug}/${nama}\n  sha256 ${sha}`);
  }
  hapusApkLama(slug);
}

/** Konfigurasi Vercel untuk build web: berkas pemuat selalu dicek ulang agar versi baru langsung terpakai. */
export function vercelConfig() {
  return {
    headers: [
      { source: "/(index.html|flutter_service_worker.js|flutter_bootstrap.js|version.json|)", headers: [{ key: "Cache-Control", value: "no-cache" }] },
    ],
  };
}

function bangunWeb(slug, opt) {
  const k = klienSiap(slug);
  const defines = dartDefines(k);
  cekAlat("flutter");
  jalankan("flutter", ["build", "web", "--release", "--no-wasm-dry-run", ...defines]);
  const tujuan = join(dirDist, slug, "web");
  rmSync(tujuan, { recursive: true, force: true });
  cpSync(join(akar, "build", "web"), tujuan, { recursive: true });
  writeFileSync(join(tujuan, "vercel.json"), JSON.stringify(vercelConfig(), null, 2) + "\n");
  log(`dist/${slug}/web siap.`);
  if (!opt.deploy) return;
  cekAlat("vercel");
  const proyek = k.WEB_PROJECT || slug;
  // Tim Vercel (WEB_SCOPE di client.env, atau VERCEL_SCOPE di .env): wajib bila
  // akun punya tim, karena CLI non-interaktif tidak memilih tim sendiri dan
  // folder web dibuat ulang tiap build (tautan .vercel lama ikut terhapus).
  const scope = k.WEB_SCOPE || envGlobal().VERCEL_SCOPE;
  const sc = scope ? ["--scope", scope] : [];
  jalankan("vercel", ["link", "--yes", "--project", proyek, "--cwd", tujuan, ...sc]);
  jalankan("vercel", ["deploy", "--prod", "--yes", "--cwd", tujuan, ...sc]);
  log(`Terbit: https://${proyek}.vercel.app`);
}

function pasang(slug) {
  bacaKlien(slug);
  const apk = apkKlien(slug);
  cekAlat("adb");
  jalankan("adb", ["install", "-r", apk]);
}

function terbit(slug, sisa) {
  const k = klienSiap(slug);
  const repo = k.UPDATE_REPO || envGlobal().UPDATE_REPO;
  const apk = sisa.includes("--tarik") || sisa.includes("--apk") ? [] : ["--apk", apkKlien(slug, { cocokPubspec: true })];
  jalankan("node", [join("scripts", "terbit_update.mjs"), "--klien", k.SUPABASE_PROJECT_REF,
    ...apk, ...(repo ? ["--repo", repo] : []), ...sisa]);
}

function migrasiBanyak(target, opt) {
  const gagalKlien = [];
  for (const s of target) {
    if (opt.all && bacaKlien(s).SETUP_BELUM_SELESAI) { log(`\n== ${s} dilewati: setup belum selesai (jalankan "new ${s}") ==`); continue; }
    try { migrasi(s, { dry: !!opt["dry-run"] }); }
    catch (e) { if (!opt.all) throw e; log(`[GAGAL] ${s}: ${e.message}`); gagalKlien.push(s); }
  }
  if (gagalKlien.length) gagal(`Migrasi gagal untuk: ${gagalKlien.join(", ")}. Klien lain sudah diproses.`);
}

async function doctor() {
  let bermasalah = 0;
  const cek = (ok, teks, wajib = true) => {
    log(`${ok ? "[ok]  " : wajib ? "[GAGAL]" : "[info]"} ${teks}`);
    if (!ok && wajib) bermasalah++;
  };
  const ada = (a) => spawnSync(WIN ? "where" : "which", [a], { stdio: "ignore", shell: WIN }).status === 0;
  cek(Number(process.versions.node.split(".")[0]) >= 18, `Node ${process.versions.node} (minimal 18)`);
  for (const a of ["flutter", "supabase"]) cek(ada(a), `${a} di PATH`);
  for (const [a, guna] of [["adb", "install"], ["vercel", "web --deploy"]]) cek(ada(a), `${a} di PATH (untuk "${guna}")`, false);

  const g = envGlobal();
  cek(!!g.SUPABASE_ACCESS_TOKEN, "SUPABASE_ACCESS_TOKEN tersimpan di .env");
  if (g.SUPABASE_ACCESS_TOKEN) {
    try {
      const orgs = await apiSupabase(g.SUPABASE_ACCESS_TOKEN, "GET", "/organizations");
      cek(true, "Token Supabase masih berlaku");
      cek(orgs.length === 1 || !!g.SUPABASE_ORG_ID, `Organisasi: ${orgs.length} (bila lebih dari 1, isi SUPABASE_ORG_ID)`);
    } catch (e) { cek(false, `Token Supabase ditolak / tidak terhubung: ${e.message}`); }
  }
  const masalah = masalahKeystore();
  cek(!masalah, masalah ?? "Keystore rilis ditemukan");

  for (const s of daftarKlien()) {
    const k = bacaKlien(s);
    const kurang = ["SUPABASE_PROJECT_REF", "SUPABASE_URL", "SUPABASE_ANON_KEY", "SUPABASE_DB_PASSWORD"].filter((x) => !k[x]);
    cek(!kurang.length && !k.SETUP_BELUM_SELESAI, `Klien ${s}: ${kurang.length ? "kurang " + kurang.join(", ") : k.SETUP_BELUM_SELESAI ? "setup belum selesai" : "lengkap"}`);
    // Token tiap klien bisa berbeda dan bisa kedaluwarsa; project gratis bisa
    // dijeda. Keduanya membuat "migrate" gagal, jadi diperiksa di sini.
    const token = tokenKlien(k, g);
    if (!token || !k.SUPABASE_PROJECT_REF) continue;
    try {
      const p = await apiSupabase(token, "GET", `/projects/${k.SUPABASE_PROJECT_REF}`);
      cek(p?.status === "ACTIVE_HEALTHY", `Klien ${s}: project bisa diakses, status ${p?.status ?? "tidak diketahui"}`);
    } catch (e) { cek(false, `Klien ${s}: token tidak bisa mengakses project (${e.message})`); }
  }
  log("\nCadangkan di luar laptop ini: folder clients/, berkas .env, android/key.properties, dan keystore.");
  if (bermasalah) gagal(`${bermasalah} masalah perlu diperbaiki.`);
}

/** Folder yang dibuang "clean". Bawaan hanya sampah yang tidak dipakai build
 *  build rilis berikutnya; [semua] membuang juga cache Gradle/Flutter.
 *  `.dart_tool/flutter_build` menyimpan satu folder per kombinasi dart-define
 *  (tiap klien, tiap test) dan tidak pernah dibersihkan Flutter sendiri. */
export function folderBersih(semua = false) {
  return semua
    ? ["build", ".dart_tool/flutter_build", "android/.gradle", "android/.kotlin"]
    : ["build/app/outputs", "build/test_cache", "build/unit_test_assets", "build/web", "build/reports", ".dart_tool/flutter_build"];
}

/** Sisa `flutter run` (debug/profile) di intermediates Gradle; rilis dibiarkan. */
export function bukanRilis(nama) {
  return /^(debug|profile)/i.test(nama);
}

function bersihkan(opt) {
  for (const d of folderBersih(!!opt.all)) rmSync(join(akar, d), { recursive: true, force: true });
  const antara = join(akar, "build", "app", "intermediates");
  for (const jenis of existsSync(antara) ? readdirSync(antara, { withFileTypes: true }) : []) {
    if (!jenis.isDirectory()) continue;
    for (const v of isiFolder(join(antara, jenis.name))) {
      if (bukanRilis(v)) rmSync(join(antara, jenis.name, v), { recursive: true, force: true });
    }
  }
  for (const s of isiFolder(dirDist)) {
    rmSync(join(dirDist, s, "web"), { recursive: true, force: true });
    hapusApkLama(s);
  }
  log("Bersih. APK versi terbaru per klien tetap ada di dist/.");
}

export async function main(argv = process.argv.slice(2)) {
  const [cmd, ...rest] = argv;
  const { pos, opt } = parseArgs(rest);
  switch (cmd) {
    case "new": return klienBaru(pos[0], opt);
    case "doctor": return doctor();
    case "clean": return bersihkan(opt);
    case "migrate": {
      const target = opt.all ? daftarKlien() : [pos[0] ?? gagal("Pakai: migrate <slug> | --all")];
      if (!target.length) gagal("Belum ada klien.");
      return migrasiBanyak(target, opt);
    }
    case "build": return bangun(pos[0] ?? gagal("Pakai: build <slug>"), opt);
    case "web": return bangunWeb(pos[0] ?? gagal("Pakai: web <slug> [--deploy]"), opt);
    case "install": return pasang(pos[0] ?? gagal("Pakai: install <slug>"));
    case "release": return terbit(pos[0] ?? gagal("Pakai: release <slug> ..."), rest.slice(1));
    case "reset-password": return resetSandi(pos[0] ?? gagal("Pakai: reset-password <slug> <email> [--jalankan]"), pos[1], opt);
    case "list": {
      const l = daftarKlien();
      log(l.length ? l.map((s) => `${s}  (${bacaKlien(s).SUPABASE_PROJECT_REF ?? "?"})`).join("\n") : "Belum ada klien.");
      return;
    }
    default:
      for (const l of readFileSync(fileURLToPath(import.meta.url), "utf8").split(/\r?\n/)) {
        if (!l.startsWith("//")) break;
        log(l.replace(/^\/\/ ?/, ""));
      }
  }
}

if (process.argv[1] && fileURLToPath(import.meta.url) === process.argv[1]) {
  main().catch((e) => { console.error(`\n[GAGAL] ${e.message}`); process.exit(1); });
}
