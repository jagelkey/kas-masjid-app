// ============================================================================
//  Terbitkan APK ke HP masjid lewat PEMBARUAN OTOMATIS.
//
//  Vendor membangun APK untuk satu masjid (project Supabase-nya di-bake lewat
//  --dart-define), lalu perintah ini mengunggahnya ke rilis GitHub
//  `klien-<ref project>` di repositori APK PUBLIK dan menulis `update.json`
//  (versi, tautan, SHA-256, catatan, versi minimum per modul). Aplikasi di HP
//  mengambil update.json saat dibuka / tiap jam; bila lebih baru dari yang
//  terpasang, muncul "Versi baru tersedia → Unduh & pasang". Unduhan dijalankan
//  DownloadManager Android sehingga tetap jalan di latar belakang.
//
//  Pemakaian (dari akar repo, sesudah `flutter build apk --release`):
//    node scripts/terbit_update.mjs                          rencana (uji coba)
//    node scripts/terbit_update.mjs --jalankan               terbitkan
//    node scripts/terbit_update.mjs --catatan "Perbaikan sinkron" --jalankan
//    node scripts/terbit_update.mjs --min-versi 2005 --min-modul qurban=1.0.5+2010 --jalankan
//    node scripts/terbit_update.mjs --tarik --jalankan       tarik tawaran
//
//  Opsi:
//    --klien <ref>      ref project Supabase masjid (bawaan: dari .env SUPABASE_URL)
//    --repo <o/n>       repo APK publik (bawaan: env UPDATE_REPO atau .env)
//    --apk <berkas>     bawaan app-arm64-v8a-release.apk (atau app-release.apk bila hanya itu)
//    --catatan <teks>   catatan rilis
//    --min-versi <kode> versi terendah yang masih diizinkan (di bawahnya "wajib")
//    --min-modul k=x.y.z+b,...  versi minimum per modul (kas, kegiatan,
//                       qurban, pengguna, sinkron)
//    --jalankan         tanpa ini hanya menampilkan rencana
//    --tarik            hapus update.json klien itu (tawaran ditarik)
//
//  Token GitHub: variabel lingkungan GITHUB_TOKEN (izin menulis "Contents"
//  pada repo APK). Hanya dipegang di memori proses ini — tidak ditulis ke
//  disk, tidak dicetak, tidak pernah masuk APK.
// ============================================================================
import { execFileSync } from "node:child_process";
import { createHash } from "node:crypto";
import http from "node:http";
import https from "node:https";
import {
  existsSync, mkdtempSync, readdirSync, readFileSync, rmSync, statSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { basename, dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const akar = join(dirname(fileURLToPath(import.meta.url)), "..");
const API = process.env.GITHUB_API_URL ?? "https://api.github.com";
const UPLOADS = process.env.GITHUB_UPLOADS_URL ?? "https://uploads.github.com";

/** Kunci modul — SAMA dengan `moduleLabels` di lib/core/update/app_update.dart
 * (scripts/test/terbit_update.test.mjs mengikat keduanya). */
export const MODUL = ["kas", "kegiatan", "qurban", "pengguna", "sinkron"];

export const tagKlien = (ref) => `klien-${ref}`;

export const urlAset = (repo, ref, berkas) =>
  `https://github.com/${repo}/releases/download/${tagKlien(ref)}/${encodeURIComponent(berkas)}`;

export const namaApk = (ref, versi) => `masjid-${ref}-v${versi.nama}-${versi.kode}.apk`;

/** `1.0.4+2005` dari pubspec.yaml. */
export function bacaVersi(teks) {
  const m = teks.match(/^version:\s*(\d+\.\d+\.\d+)\+(\d+)\s*$/m);
  if (!m) throw new Error("pubspec.yaml: tidak ada baris `version: x.y.z+build`.");
  return { nama: m[1], kode: Number(m[2]) };
}

/** `flutter build apk --split-per-abi` menimpa versionCode menjadi
 * `abi * 1000 + build` (FlutterPlugin.kt: armeabi-v7a=1, arm64-v8a=2,
 * x86_64=4). Yang dibandingkan aplikasi adalah versionCode TERPASANG dari
 * Android, jadi manifest harus memuat angka yang sama dengan APK-nya. */
export function offsetAbi(namaBerkas) {
  // Juga nama dari `client.mjs build` (masjid-<slug>-<versi>-arm64-v8a.apk):
  // dulu hanya nama keluaran Flutter dikenali, sehingga rilis lewat
  // `client.mjs release` tercatat tanpa offset (2007 < 4006 terpasang) dan
  // HP tidak pernah ditawari pembaruan.
  const m = basename(namaBerkas).match(/(?:^|-)(armeabi-v7a|arm64-v8a|x86_64)(?:-release)?\.apk$/);
  return m ? { "armeabi-v7a": 1000, "arm64-v8a": 2000, x86_64: 4000 }[m[1]] : 0;
}

/** APK yang akan diterbitkan dari folder keluaran Flutter.
 *
 * Universal (versionCode = build) dan split arm64 (versionCode = 2000 + build)
 * TIDAK bisa saling menggantikan: HP yang terpasang split tidak akan pernah
 * menerima universal (dianggap lebih lama, dan Android menolak downgrade).
 * Maka bila keduanya ada, jangan menebak dari waktu berkas — minta `--apk`. */
export function pilihApk(dir) {
  const ada = (n) => existsSync(join(dir, n));
  const universal = ada("app-release.apk");
  const arm64 = ada("app-arm64-v8a-release.apk");
  if (universal && arm64) {
    throw new Error(
      "Ada APK universal DAN split arm64 di " + dir + ". Pilih yang jenisnya sama dengan " +
      "yang terpasang di HP klien lewat --apk (client.mjs install memasang arm64-v8a).",
    );
  }
  if (arm64) return join(dir, "app-arm64-v8a-release.apk");
  if (universal) return join(dir, "app-release.apk");
  return undefined;
}

/** `SUPABASE_URL=https://abc.supabase.co` → `abc`. */
export function refDariUrl(url) {
  const host = (() => { try { return new URL(url).hostname; } catch { return ""; } })();
  const ref = host.split(".")[0].toLowerCase();
  return /^[a-z0-9-]{3,63}$/.test(ref) ? ref : null;
}

export function bacaEnv(teks) {
  const hasil = {};
  for (const baris of teks.split(/\r?\n/)) {
    const m = baris.match(/^\s*([A-Z0-9_]+)\s*=\s*(.*?)\s*$/);
    if (m) hasil[m[1]] = m[2].replace(/^["']|["']$/g, "");
  }
  return hasil;
}

/** `--min-modul qurban=1.0.5+2010` → `{qurban: {code: 2010, name: "1.0.5"}}`. */
export function bacaMinimumModul(teks) {
  const hasil = {};
  for (const bagian of (teks ?? "").split(",").map((x) => x.trim()).filter(Boolean)) {
    const m = bagian.match(/^([a-z_]{2,40})=(\d+\.\d+\.\d+)\+(\d+)$/);
    if (!m) throw new Error(`--min-modul "${bagian}": tulis <modul>=<x.y.z>+<build>, mis. qurban=1.0.5+2010.`);
    if (!MODUL.includes(m[1])) throw new Error(`Modul "${m[1]}" tidak dikenal. Pilihan: ${MODUL.join(", ")}.`);
    hasil[m[1]] = { code: Number(m[3]), name: m[2] };
  }
  return hasil;
}

/** Isi update.json — dibaca `UpdateOffer.fromJson` di aplikasi. */
export function buatManifest({ repo, ref, versi, berkas, sha256, size, catatan, minVersi, minModul }) {
  const minKode = Number(minVersi ?? 0);
  if (!Number.isInteger(minKode) || minKode < 0) throw new Error("--min-versi harus bilangan bulat >= 0.");
  if (minKode > versi.kode) throw new Error(`--min-versi ${minKode} lebih tinggi dari versi yang diterbitkan (${versi.kode}).`);
  for (const [k, v] of Object.entries(minModul)) {
    if (v.code > versi.kode) throw new Error(`Minimum modul ${k} (${v.code}) lebih tinggi dari versi yang diterbitkan (${versi.kode}).`);
  }
  return {
    version_name: versi.nama,
    version_code: versi.kode,
    url: urlAset(repo, ref, berkas),
    sha256,
    size,
    notes: catatan ?? null,
    min_version_code: minKode,
    module_min: minModul,
    published_at: new Date().toISOString(),
  };
}

// ── Pemindai rahasia: APK ini DIUNDUH SIAPA SAJA dari repo publik ────────────
const POLA_TEKS = [
  ["token GitHub", /(github_pat_|ghp_|gho_)[A-Za-z0-9_]{20,}/],
  ["token Management API Supabase (sbp_)", /sbp_[0-9a-f]{40}/],
  ["kunci privat", /-----BEGIN [A-Z ]*PRIVATE KEY-----/],
  ["kunci rahasia Supabase (sb_secret_)", /sb_secret_[A-Za-z0-9_-]{20,}/],
];
const POLA_JWT = /eyJ[A-Za-z0-9_-]{10,}\.eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}/g;

/** Nama rahasia yang muncul di [isi] (latin1 — biner aman). Kunci anon Supabase
 * memang ikut APK (dilindungi RLS) dan lolos; JWT ber-role service_role tidak. */
export function cariRahasia(isi) {
  const teks = Buffer.isBuffer(isi) ? isi.toString("latin1") : String(isi);
  const temuan = POLA_TEKS.filter(([, re]) => re.test(teks)).map(([n]) => n);
  for (const jwt of teks.match(POLA_JWT) ?? []) {
    try {
      const payload = JSON.parse(Buffer.from(jwt.split(".")[1], "base64url").toString("utf8"));
      if (payload.role === "service_role") { temuan.push("JWT service_role"); break; }
    } catch { /* bukan JWT sungguhan */ }
  }
  return temuan;
}

export function pindaiApk(jalur) {
  const tmp = mkdtempSync(join(tmpdir(), "apk-pindai-"));
  try {
    const tar = process.platform === "win32"
      ? join(process.env.SystemRoot ?? "C:\\Windows", "System32", "tar.exe")
      : "bsdtar";
    execFileSync(tar, ["-xf", jalur, "-C", tmp], { stdio: "ignore" });
    const temuan = [];
    const jalan = (dir) => {
      for (const n of readdirSync(dir)) {
        const p = join(dir, n);
        if (statSync(p).isDirectory()) jalan(p);
        else for (const t of cariRahasia(readFileSync(p))) temuan.push(`${t} di ${p.slice(tmp.length + 1)}`);
      }
    };
    jalan(tmp);
    return temuan;
  } finally {
    rmSync(tmp, { recursive: true, force: true });
  }
}

export function bacaArgumen(argv) {
  const a = { jalankan: false, tarik: false };
  const nilai = new Set(["klien", "repo", "apk", "catatan", "min-versi", "min-modul"]);
  for (let i = 0; i < argv.length; i++) {
    const k = argv[i];
    if (k === "--jalankan") a.jalankan = true;
    else if (k === "--tarik") a.tarik = true;
    else if (k.startsWith("--") && nilai.has(k.slice(2))) {
      const v = argv[++i];
      if (v === undefined || v.startsWith("--")) throw new Error(`${k} butuh nilai.`);
      a[k.slice(2)] = v;
    } else throw new Error(`Opsi tidak dikenal: ${k}`);
  }
  return a;
}

// ── GitHub ────────────────────────────────────────────────────────────────
async function gh(token, metode, jalur, { json, body, tipe, basis = API, ok = [200, 201, 204] } = {}) {
  const res = await fetch(`${basis}${jalur}`, {
    method: metode,
    headers: {
      authorization: `Bearer ${token}`,
      accept: "application/vnd.github+json",
      "x-github-api-version": "2022-11-28",
      "user-agent": "terbit-update",
      ...(json ? { "content-type": "application/json" } : {}),
      ...(tipe ? { "content-type": tipe } : {}),
    },
    body: json ? JSON.stringify(json) : body,
  });
  if (!ok.includes(res.status)) {
    const teks = (await res.text()).slice(0, 300);
    // Token tidak pernah ada di pesan galat; hanya metode, jalur, status.
    throw new Error(`GitHub ${metode} ${jalur} → ${res.status}: ${teks}`);
  }
  return res.status === 204 ? null : res.json().catch(() => null);
}

/** Unggah aset lewat `https` bertipe stream: `fetch` bawaan Node membatalkan
 * permintaan bila respons belum datang dalam 5 menit, padahal APK ±70 MB di
 * koneksi lambat bisa lebih lama dari itu (galat "fetch failed"). */
function unggahAset(token, repo, rilisId, nama, isi, tipe) {
  return new Promise((selesai, gagal) => {
    const url = new URL(`${UPLOADS}/repos/${repo}/releases/${rilisId}/assets?name=${encodeURIComponent(nama)}`);
    const req = (url.protocol === "http:" ? http : https).request(url, {
      method: "POST",
      headers: {
        authorization: `Bearer ${token}`,
        accept: "application/vnd.github+json",
        "x-github-api-version": "2022-11-28",
        "user-agent": "terbit-update",
        "content-type": tipe,
        "content-length": isi.length,
      },
    }, (res) => {
      const bagian = [];
      res.on("data", (c) => bagian.push(c));
      res.on("end", () => {
        const teks = Buffer.concat(bagian).toString("utf8").slice(0, 300);
        if (res.statusCode === 201) selesai();
        else gagal(new Error(`GitHub unggah ${nama} → ${res.statusCode}: ${teks}`));
      });
    });
    req.on("error", gagal);
    const potong = 256 * 1024;
    let terkirim = 0;
    let lapor = 0;
    const kirim = () => {
      while (terkirim < isi.length) {
        const ok = req.write(isi.subarray(terkirim, terkirim + potong));
        terkirim = Math.min(isi.length, terkirim + potong);
        const persen = Math.floor((terkirim / isi.length) * 10) * 10;
        if (isi.length > 1048576 && persen > lapor) { lapor = persen; console.log(`  mengunggah ${nama}: ${persen}%`); }
        if (!ok) return req.once("drain", kirim);
      }
      req.end();
    };
    kirim();
  });
}

/** Ulangi unggahan yang putus; aset setengah jadi dengan nama sama dihapus dulu. */
export async function unggahDenganUlang(token, repo, rilisId, nama, isi, tipe, percobaan = 4) {
  for (let i = 1; ; i++) {
    try {
      return await unggahAset(token, repo, rilisId, nama, isi, tipe);
    } catch (e) {
      if (i >= percobaan) throw new Error(`${e.message}${e.code ? ` (${e.code})` : ""}`);
      console.log(`  unggahan putus (${e.code ?? e.message}); mencoba lagi ${i}/${percobaan - 1}…`);
      await new Promise((r) => setTimeout(r, 3000 * i));
      const rl = await gh(token, "GET", `/repos/${repo}/releases/${rilisId}`);
      for (const a of (rl.assets ?? []).filter((x) => x.name === nama)) {
        await gh(token, "DELETE", `/repos/${repo}/releases/assets/${a.id}`);
      }
    }
  }
}

async function terbitkan({ token, repo, ref, versi, apk, berkas, manifest, catatan }) {
  const info = await gh(token, "GET", `/repos/${repo}`);
  if (info.private) throw new Error(`Repo ${repo} PRIVAT: HP tidak bisa mengunduh tanpa login. Gunakan repo publik.`);
  const tag = tagKlien(ref);
  let rilis = await gh(token, "GET", `/repos/${repo}/releases/tags/${encodeURIComponent(tag)}`, { ok: [200, 404] });
  if (!rilis || !rilis.id) {
    rilis = await gh(token, "POST", `/repos/${repo}/releases`, {
      json: { tag_name: tag, name: `Klien ${ref}`, body: `APK untuk klien ${ref}`, make_latest: "false" },
    });
  }
  const lama = rilis.assets ?? [];
  const hapus = (a) => gh(token, "DELETE", `/repos/${repo}/releases/assets/${a.id}`);
  // Urutan: APK baru dulu, baru update.json — tawaran tidak pernah menunjuk
  // berkas yang belum ada.
  for (const a of lama.filter((x) => x.name === berkas)) await hapus(a);
  await unggahDenganUlang(token, repo, rilis.id, berkas, apk, "application/vnd.android.package-archive");
  for (const a of lama.filter((x) => x.name === "update.json")) await hapus(a);
  await unggahDenganUlang(token, repo, rilis.id, "update.json", Buffer.from(JSON.stringify(manifest, null, 2)), "application/json");
  // Hanya APK terbaru per klien disimpan.
  for (const a of lama.filter((x) => x.name.endsWith(".apk") && x.name !== berkas)) await hapus(a);
  if (catatan) await gh(token, "PATCH", `/repos/${repo}/releases/${rilis.id}`, { json: { body: catatan } });
}

async function tarikTawaran({ token, repo, ref }) {
  const rilis = await gh(token, "GET", `/repos/${repo}/releases/tags/${encodeURIComponent(tagKlien(ref))}`, { ok: [200, 404] });
  if (!rilis?.id) return 0;
  const target = (rilis.assets ?? []).filter((a) => a.name === "update.json");
  for (const a of target) await gh(token, "DELETE", `/repos/${repo}/releases/assets/${a.id}`);
  return target.length;
}

async function verifikasi(manifest, ref, repo) {
  const uri = `https://github.com/${repo}/releases/download/${tagKlien(ref)}/update.json`;
  const m = await fetch(uri, { redirect: "follow" });
  if (m.status !== 200) throw new Error(`update.json publik belum bisa diunduh (HTTP ${m.status}).`);
  const j = await m.json();
  if (j.version_code !== manifest.version_code) throw new Error("update.json publik belum memuat versi baru (cache GitHub?). Coba lagi sebentar lagi.");
  const a = await fetch(manifest.url, { method: "HEAD", redirect: "follow" });
  if (a.status !== 200) throw new Error(`APK publik belum bisa diunduh (HTTP ${a.status}).`);
  const len = Number(a.headers.get("content-length") ?? 0);
  if (len && len !== manifest.size) throw new Error(`Ukuran APK di GitHub (${len}) ≠ ${manifest.size}.`);
}

export async function main(argv = process.argv.slice(2)) {
  const a = bacaArgumen(argv);
  const envBerkas = join(akar, ".env");
  const env = { ...(existsSync(envBerkas) ? bacaEnv(readFileSync(envBerkas, "utf8")) : {}), ...process.env };
  const ref = a.klien ?? refDariUrl(env.SUPABASE_URL ?? "");
  if (!ref) throw new Error("Klien tidak diketahui: beri --klien <ref> atau isi SUPABASE_URL di .env.");
  const repo = a.repo ?? env.UPDATE_REPO;
  if (!repo || !/^[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+$/.test(repo)) throw new Error("Repo APK tidak diketahui: beri --repo pemilik/nama atau isi UPDATE_REPO.");
  const token = process.env.GITHUB_TOKEN;
  if (a.jalankan && !token) throw new Error("Set GITHUB_TOKEN di sesi terminal ini (tidak disimpan ke berkas).");

  if (a.tarik) {
    console.log(`Tarik tawaran klien ${ref} dari ${repo}${a.jalankan ? "" : "  [uji coba]"}`);
    if (a.jalankan) console.log(`update.json dihapus: ${await tarikTawaran({ token, repo, ref })} berkas.`);
    return;
  }

  const keluaran = join(akar, "build", "app", "outputs", "flutter-apk");
  const jalur = a.apk ?? pilihApk(keluaran);
  if (!jalur || !existsSync(jalur)) throw new Error(`APK tidak ada di ${keluaran}. Jalankan flutter build apk --split-per-abi --release dulu.`);
  const dasar = bacaVersi(readFileSync(join(akar, "pubspec.yaml"), "utf8"));
  const offset = offsetAbi(jalur);
  const versi = { nama: dasar.nama, kode: dasar.kode + offset };
  const apk = readFileSync(jalur);
  const sha256 = createHash("sha256").update(apk).digest("hex");
  const berkas = namaApk(ref, versi);
  // Angka build di --min-versi / --min-modul ditulis seperti di pubspec;
  // offset ABI ditambahkan agar sebanding dengan versionCode terpasang.
  const minModul = Object.fromEntries(Object.entries(bacaMinimumModul(a["min-modul"]))
    .map(([k, v]) => [k, { ...v, code: v.code + offset }]));
  const minVersi = a["min-versi"] === undefined ? undefined : Number(a["min-versi"]) + offset;
  const manifest = buatManifest({
    repo, ref, versi, berkas, sha256, size: apk.length, catatan: a.catatan, minVersi, minModul,
  });

  console.log(`Klien      : ${ref}`);
  console.log(`Repo APK   : ${repo}  (rilis ${tagKlien(ref)})`);
  console.log(`Versi      : ${versi.nama}+${versi.kode}${offset ? `  (pubspec ${dasar.kode} + offset ABI ${offset})` : ""}`);
  console.log(`APK        : ${basename(jalur)} → ${berkas} (${(apk.length / 1048576).toFixed(1)} MB)`);
  console.log(`SHA-256    : ${sha256}`);
  console.log(`Minimum    : versi ${manifest.min_version_code || "-"} · modul ${JSON.stringify(manifest.module_min)}`);
  console.log(`Catatan    : ${manifest.notes ?? "-"}`);

  const temuan = pindaiApk(jalur);
  if (temuan.length) throw new Error(`APK memuat rahasia, TIDAK diterbitkan:\n  - ${temuan.join("\n  - ")}`);
  console.log("Pindai rahasia: bersih.");

  if (!a.jalankan) { console.log("\nUji coba saja. Tambahkan --jalankan untuk menerbitkan."); return; }
  await terbitkan({ token, repo, ref, versi, apk, berkas, manifest, catatan: a.catatan });
  await verifikasi(manifest, ref, repo);
  console.log(`\nTerbit. HP klien ${ref} akan menawarkan ${versi.nama}+${versi.kode} saat aplikasi dibuka.`);
}

if (process.argv[1] && fileURLToPath(import.meta.url) === process.argv[1]) {
  main().catch((e) => { console.error(`GAGAL: ${e.message}${e.cause ? ` (${e.cause.code ?? e.cause.message})` : ""}`); process.exit(1); });
}
