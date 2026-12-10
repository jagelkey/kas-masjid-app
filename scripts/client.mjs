// ============================================================================
//  client.mjs — satu pintu untuk semua pekerjaan per-masjid (klien).
//
//  Tanpa dependensi npm. Token Supabase TIDAK perlu diketik: dibaca otomatis
//  dari SUPABASE_ACCESS_TOKEN (env OS) atau dari `.env` di akar repo (berkas
//  itu di-ignore git). Cukup isi sekali per mesin.
//
//    node scripts/client.mjs new <slug> [--region ap-southeast-1] [--dry-run]
//        Buat project Supabase baru, terapkan semua migrasi, deploy Edge
//        Function, matikan "confirm email", simpan kredensial ke
//        clients/<slug>/client.env. Satu perintah, tanpa klik dashboard.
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
//
//  Hanya SUPABASE_URL + SUPABASE_ANON_KEY yang boleh masuk APK. Password DB
//  dan access token tetap di mesin ini.
// ============================================================================
import { spawnSync } from "node:child_process";
import { createHash, randomInt } from "node:crypto";
import {
  copyFileSync, cpSync, existsSync, rmSync, mkdirSync, readdirSync, readFileSync, writeFileSync,
} from "node:fs";
import { dirname, join } from "node:path";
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

export function anonKeyDari(daftar) {
  const k = (Array.isArray(daftar) ? daftar : []).find((x) => x?.name === "anon" && x?.api_key);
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

/** Argumen yang aman dicetak: tanpa nilai --db-password dan tanpa dart-define. */
export function argsAman(args) {
  return args
    .map((a, i) => (args[i - 1] === "--db-password" ? "***" : a))
    .filter((a) => !a.startsWith("--dart-define"));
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
  const ref = k.SUPABASE_PROJECT_REF ?? gagal(`SUPABASE_PROJECT_REF kosong untuk ${slug}`);
  const pw = k.SUPABASE_DB_PASSWORD ?? gagal(`SUPABASE_DB_PASSWORD kosong untuk ${slug}`);
  const g = envGlobal();
  const env = { SUPABASE_DB_PASSWORD: pw, ...(g.SUPABASE_ACCESS_TOKEN ? { SUPABASE_ACCESS_TOKEN: g.SUPABASE_ACCESS_TOKEN } : {}) };
  log(`\n== ${slug} (${ref}) ==`);
  jalankan("supabase", ["link", "--project-ref", ref, "--yes"], { env });
  jalankan("supabase", ["db", "push", "--include-all", "--yes", ...(dry ? ["--dry-run"] : [])], { env });
  if (!dry) jalankan("supabase", ["functions", "deploy", "admin-users", "--project-ref", ref], { env });
}

async function klienBaru(slug, opt) {
  if (!validSlug(slug)) gagal("Pakai: node scripts/client.mjs new <slug>   (slug: huruf kecil/angka/-, mis. al-althaf)");
  if (existsSync(berkasKlien(slug))) gagal(`Klien "${slug}" sudah ada (clients/${slug}/client.env).`);
  const g = envGlobal();
  const token = g.SUPABASE_ACCESS_TOKEN;
  const region = opt.region ?? g.SUPABASE_REGION ?? "ap-southeast-1";
  const nama = `app-kasi-masjid-${slug}`;
  if (opt["dry-run"]) {
    log(`[uji coba] akan membuat project "${nama}" region ${region}; token ${token ? "ada" : "TIDAK ADA (isi SUPABASE_ACCESS_TOKEN di .env)"}.`);
    log("[uji coba] lalu: tunggu siap -> link -> db push -> deploy admin-users -> confirm-email off -> simpan clients/" + slug + "/client.env");
    return;
  }
  if (!token) gagal("SUPABASE_ACCESS_TOKEN tidak ditemukan. Isi sekali di .env (lihat .env.example); tidak perlu diketik lagi.");
  cekAlat("supabase");
  const env = { SUPABASE_ACCESS_TOKEN: token };

  let org = opt.org ?? g.SUPABASE_ORG_ID;
  if (!org) {
    const r = jalankan("supabase", ["orgs", "list", "-o", "json"], { env, tangkap: true });
    const orgs = JSON.parse(r.stdout || "[]");
    if (orgs.length !== 1) gagal(`Ada ${orgs.length} organisasi; isi SUPABASE_ORG_ID di .env atau pakai --org <id>.`);
    org = orgs[0].id;
  }

  const pw = genPassword();
  log(`Membuat project ${nama} (${region}) ...`);
  const r = jalankan("supabase", ["projects", "create", nama, "--org-id", org, "--db-password", pw, "--region", region, "-o", "json"], { env, tangkap: true });
  const ref = refDariOutput(r.stdout) ?? gagal(`Tidak bisa membaca ref project dari output:\n${r.stdout}`);
  // Simpan SEGERA: password DB hanya diketahui sekarang.
  const data = { SUPABASE_PROJECT_REF: ref, SUPABASE_URL: `https://${ref}.supabase.co`, SUPABASE_DB_PASSWORD: pw };
  simpanKlien(slug, data);
  log(`Project ${ref} dibuat; kredensial disimpan di clients/${slug}/client.env`);

  log("Menunggu project siap (bisa 1–3 menit) ...");
  let anon = null;
  for (let i = 0; i < 40 && !anon; i++) {
    await new Promise((s) => setTimeout(s, 8000));
    const k = jalankan("supabase", ["projects", "api-keys", "--project-ref", ref, "-o", "json"], { env, tangkap: true, boleh_gagal: true });
    if (k.status === 0) { try { anon = anonKeyDari(JSON.parse(k.stdout)); } catch { /* belum siap */ } }
  }
  if (!anon) gagal(`Project ${ref} belum siap / anon key tak terbaca. Ulangi nanti: node scripts/client.mjs migrate ${slug} (isi SUPABASE_ANON_KEY manual bila perlu).`);
  simpanKlien(slug, { ...data, SUPABASE_ANON_KEY: anon });

  // Database baru butuh beberapa detik sebelum menerima koneksi.
  let ok = false;
  for (let i = 0; i < 6 && !ok; i++) {
    try { migrasi(slug); ok = true; } catch (e) { if (i === 5) throw e; log("Database belum siap, coba lagi ..."); await new Promise((s) => setTimeout(s, 15000)); }
  }

  try {
    await apiSupabase(token, "PATCH", `/projects/${ref}/config/auth`, { mailer_autoconfirm: true });
    log("Auth: konfirmasi email dimatikan.");
  } catch (e) {
    log(`PERINGATAN: gagal mematikan "Confirm email" otomatis (${e.message}). Matikan manual: Authentication > Providers > Email.`);
  }
  log(`\nSelesai. Berikutnya:\n  node scripts/client.mjs build ${slug}\n  lalu buka app -> "Daftarkan Masjid Baru" untuk membuat admin pertama.`);
}

function bangun(slug, opt) {
  const k = bacaKlien(slug);
  const defines = dartDefines({ UPDATE_REPO: envGlobal().UPDATE_REPO, ...k });
  cekAlat("flutter");
  if (!existsSync(join(akar, ".dart_tool", "package_config.json"))) jalankan("flutter", ["pub", "get"]);
  const abi = opt["all-abi"] ? [] : ["--target-platform", "android-arm64"];
  jalankan("flutter", ["build", "apk", "--release", "--split-per-abi", ...abi, ...defines]);
  const keluar = join(akar, "build", "app", "outputs", "flutter-apk");
  const versi = (readFileSync(join(akar, "pubspec.yaml"), "utf8").match(/^version:\s*(\S+)/m) ?? [])[1] ?? "0";
  const tujuan = join(dirDist, slug);
  mkdirSync(tujuan, { recursive: true });
  for (const f of readdirSync(keluar).filter((n) => /^app-.*-release\.apk$/.test(n))) {
    const nama = `masjid-${slug}-${versi.replace("+", "_")}-${f.replace(/^app-|-release\.apk$/g, "")}.apk`;
    copyFileSync(join(keluar, f), join(tujuan, nama));
    const sha = createHash("sha256").update(readFileSync(join(tujuan, nama))).digest("hex");
    log(`dist/${slug}/${nama}\n  sha256 ${sha}`);
  }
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
  const k = bacaKlien(slug);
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
  const dir = join(dirDist, slug);
  const apk = existsSync(dir) ? readdirSync(dir).filter((n) => /arm64.*\.apk$/.test(n)).sort().pop() : null;
  if (!apk) gagal(`Belum ada APK untuk ${slug}. Jalankan: node scripts/client.mjs build ${slug}`);
  cekAlat("adb");
  jalankan("adb", ["install", "-r", join(dir, apk)]);
}

function terbit(slug, sisa) {
  const k = bacaKlien(slug);
  const g = envGlobal();
  jalankan("node", [join("scripts", "terbit_update.mjs"), "--klien", k.SUPABASE_PROJECT_REF,
    "--apk", join(dirDist, slug, (existsSync(join(dirDist, slug)) ? readdirSync(join(dirDist, slug)) : []).filter((n) => /arm64.*\.apk$/.test(n)).sort().pop() ?? gagal("Belum ada APK; build dulu.")),
    ...(k.UPDATE_REPO || g.UPDATE_REPO ? ["--repo", k.UPDATE_REPO || g.UPDATE_REPO] : []), ...sisa]);
}

export async function main(argv = process.argv.slice(2)) {
  const [cmd, ...rest] = argv;
  const { pos, opt } = parseArgs(rest);
  switch (cmd) {
    case "new": return klienBaru(pos[0], opt);
    case "migrate": {
      const target = opt.all ? daftarKlien() : [pos[0] ?? gagal("Pakai: migrate <slug> | --all")];
      if (!target.length) gagal("Belum ada klien.");
      for (const s of target) migrasi(s, { dry: !!opt["dry-run"] });
      return;
    }
    case "build": return bangun(pos[0] ?? gagal("Pakai: build <slug>"), opt);
    case "web": return bangunWeb(pos[0] ?? gagal("Pakai: web <slug> [--deploy]"), opt);
    case "install": return pasang(pos[0] ?? gagal("Pakai: install <slug>"));
    case "release": return terbit(pos[0] ?? gagal("Pakai: release <slug> ..."), rest.slice(1));
    case "list": {
      const l = daftarKlien();
      log(l.length ? l.map((s) => `${s}  (${bacaKlien(s).SUPABASE_PROJECT_REF ?? "?"})`).join("\n") : "Belum ada klien.");
      return;
    }
    default:
      log(readFileSync(fileURLToPath(import.meta.url), "utf8").split("\n").slice(1, 29).map((l) => l.replace(/^\/\/ ?/, "")).join("\n"));
  }
}

if (process.argv[1] && fileURLToPath(import.meta.url) === process.argv[1]) {
  main().catch((e) => { console.error(`\n[GAGAL] ${e.message}`); process.exit(1); });
}
