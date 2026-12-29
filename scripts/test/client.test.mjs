import test from "node:test";
import assert from "node:assert/strict";
import {
  anonKeyDari, apkLama, argsAman, storeFileDari, urutApk, dartDefines, formatEnv, genPassword, parseArgs, parseEnv, refDariOutput, validSlug, vercelConfig, folderBersih, tokenKlien, gradleArgs, kunciAdminDari, pulihkanAkun, bukanRilis,
} from "../client.mjs";
import { readdirSync } from "node:fs";

test("parseEnv/formatEnv round-trip, abaikan komentar", () => {
  const e = parseEnv("# c\nA=1\nB = \"x y\"\n");
  assert.deepEqual(e, { A: "1", B: "x y" });
  assert.deepEqual(parseEnv(formatEnv({ A: "1", B: "2" })), { A: "1", B: "2" });
});

test("validSlug", () => {
  for (const ok of ["al-althaf", "masjid1", "a"]) assert.ok(validSlug(ok), ok);
  for (const bad of ["", "Al", "a_b", "-a", "a-", "a--b", "../x", "a b"]) assert.ok(!validSlug(bad), bad);
});

test("genPassword: panjang & karakter aman untuk shell/URL", () => {
  const p = genPassword();
  assert.equal(p.length, 28);
  assert.match(p, /^[A-Za-z0-9]+$/);
  assert.notEqual(p, genPassword());
});

test("refDariOutput: JSON dan teks", () => {
  assert.equal(refDariOutput('{"id":"abcdefghijklmnopqrst","name":"x"}'), "abcdefghijklmnopqrst");
  assert.equal(refDariOutput("Created project abcdefghijklmnopqrst ok"), "abcdefghijklmnopqrst");
  assert.equal(refDariOutput("tidak ada"), null);
});

test("anonKeyDari", () => {
  assert.equal(anonKeyDari([{ name: "service_role", api_key: "s" }, { name: "anon", api_key: "a" }]), "a");
  assert.equal(anonKeyDari([{ name: "anon", api_key: null }]), null);
  assert.equal(anonKeyDari(null), null);
});

test("anonKeyDari: project tanpa anon memakai publishable, tidak pernah secret", () => {
  const rahasia = { name: "default", type: "secret", api_key: "sb_secret_x" };
  const publik = { name: "default", type: "publishable", api_key: "sb_publishable_x" };
  assert.equal(anonKeyDari([rahasia, publik]), "sb_publishable_x");
  assert.equal(anonKeyDari([rahasia]), null);
  assert.equal(anonKeyDari([publik, { name: "anon", type: "legacy", api_key: "a" }]), "a");
});

test("folderBersih: bawaan menyisakan cache yang mempercepat build", () => {
  for (const d of folderBersih()) assert.ok(!d.includes("intermediates") && !d.startsWith("android/") && d !== "build", d);
  assert.ok(folderBersih(true).includes("build"));
  assert.ok(bukanRilis("debug") && bukanRilis("debug-mergeJavaRes") && bukanRilis("profile"));
  assert.ok(!bukanRilis("release") && !bukanRilis("release-mergeJavaRes"));
});

test("migrasi: versi (angka di depan nama berkas) unik", () => {
  const berkas = readdirSync(new URL("../../supabase/migrations/", import.meta.url)).filter((f) => f.endsWith(".sql"));
  const versi = berkas.map((f) => f.match(/^(\d+)_[a-z0-9_]+\.sql$/)?.[1]);
  assert.ok(versi.every(Boolean), "nama harus <angka>_<nama>.sql");
  assert.equal(new Set(versi).size, versi.length, "dua migrasi berversi sama ditolak Supabase");
});

test("dartDefines: hanya URL+anon (+UPDATE_REPO); tidak pernah rahasia", () => {
  const d = dartDefines({ SUPABASE_URL: "u", SUPABASE_ANON_KEY: "k", SUPABASE_DB_PASSWORD: "pw", UPDATE_REPO: "o/r" });
  assert.deepEqual(d, ["--dart-define=SUPABASE_URL=u", "--dart-define=SUPABASE_ANON_KEY=k", "--dart-define=UPDATE_REPO=o/r"]);
  assert.ok(!d.join(" ").includes("pw"));
  assert.throws(() => dartDefines({ SUPABASE_URL: "u" }), /SUPABASE_ANON_KEY/);
});

test("parseArgs", () => {
  const { pos, opt } = parseArgs(["x", "--region", "eu-west-1", "--dry-run"]);
  assert.deepEqual(pos, ["x"]);
  assert.deepEqual(opt, { region: "eu-west-1", "dry-run": true });
});

test("argsAman: password DB dan dart-define tidak pernah tercetak", () => {
  const a = argsAman(["projects", "create", "x", "--db-password", "RAHASIA", "--dart-define=K=v", "--region", "r"]);
  assert.deepEqual(a, ["projects", "create", "x", "--db-password", "***", "--region", "r"]);
});

test("vercelConfig: berkas pemuat Flutter tidak di-cache", () => {
  const src = vercelConfig().headers.map((h) => h.source).join(" ");
  for (const f of ["index.html", "flutter_bootstrap.js", "flutter_service_worker.js"]) assert.ok(src.includes(f), f);
});

test("urutApk: versi dibandingkan sebagai angka, per klien dan per ABI", () => {
  const d = [
    "masjid-a-1.0.10_2010-arm64-v8a.apk", "masjid-a-1.0.9_2009-arm64-v8a.apk",
    "masjid-a-1.0.9_2009-x86_64.apk", "masjid-a-b-9.9.9_9999-arm64-v8a.apk", "catatan.txt",
  ];
  assert.equal(urutApk(d, "a").at(-1), "masjid-a-1.0.10_2010-arm64-v8a.apk");
  assert.deepEqual(apkLama(d, "a"), ["masjid-a-1.0.9_2009-arm64-v8a.apk"]);
});

test("storeFileDari: escape Java properties", () => {
  assert.equal(storeFileDari("a=1\nstoreFile=D\\:\\\\k\\\\x.jks\n"), "D:\\k\\x.jks");
  assert.equal(storeFileDari("storeFile=D:/k/x.jks"), "D:/k/x.jks");
  assert.equal(storeFileDari("keyAlias=a"), null);
});

test("tokenKlien: token klien mengalahkan token vendor", () => {
  const vendor = { SUPABASE_ACCESS_TOKEN: "v" };
  assert.equal(tokenKlien({ SUPABASE_ACCESS_TOKEN: "k" }, vendor), "k");
  assert.equal(tokenKlien({}, vendor), "v");
  assert.equal(tokenKlien(null, {}), null);
});

test("gradleArgs: ID dan nama app per klien, bawaan bila kosong", () => {
  assert.deepEqual(gradleArgs({}), []);
  assert.deepEqual(gradleArgs({ APP_ID_SUFFIX: "alquba", APP_NAME: "Masjid Al-Quba" }),
    ["--android-project-arg=appIdSuffix=alquba", "--android-project-arg=appName=Masjid Al-Quba"]);
  assert.throws(() => gradleArgs({ APP_ID_SUFFIX: "al-quba" }), /APP_ID_SUFFIX/);
});

test("kunciAdminDari: secret key didahulukan, publik tidak pernah", () => {
  const lama = { name: "service_role", type: "legacy", api_key: "eyJ.a.b" };
  const baru = { name: "default", type: "secret", api_key: "sb_secret_x" };
  const publik = { name: "anon", type: "legacy", api_key: "a" };
  assert.equal(kunciAdminDari([publik, lama, baru]), "sb_secret_x");
  assert.equal(kunciAdminDari([publik, lama]), "eyJ.a.b");
  assert.equal(kunciAdminDari([publik, { name: "default", type: "secret", api_key: null }]), null);
  assert.equal(kunciAdminDari(null), null);
});

/** Project palsu: dua halaman akun, profil, dan catatan permintaan. */
function projectPalsu() {
  const kirim = [];
  const halaman = [[{ id: "u1", email: "lain@x.id" }], [{ id: "u2", email: "Admin@x.id" }], []];
  const ambil = async (url, { method, headers, body }) => {
    kirim.push({ method, url, headers, body });
    const u = new URL(url);
    const data = u.pathname === "/auth/v1/admin/users" ? { users: halaman[Number(u.searchParams.get("page")) - 1] ?? [] }
      : u.pathname === "/rest/v1/profiles" ? [{ full_name: "Pak Admin", role: "admin" }]
      : {};
    return { ok: true, status: 200, json: async () => data, text: async () => "" };
  };
  return { kirim, ambil };
}

test("pulihkanAkun: tanpa --jalankan tidak mengubah apa pun", async () => {
  const p = projectPalsu();
  const h = await pulihkanAkun({ url: "https://p.test", key: "sb_secret_x", email: " admin@x.id ", ambil: p.ambil });
  assert.equal(h.sandi, null);
  assert.equal(h.profil.role, "admin");
  assert.ok(p.kirim.every((k) => k.method === "GET"));
});

test("pulihkanAkun: sandi baru dikirim ke akun yang tepat", async () => {
  const p = projectPalsu();
  const h = await pulihkanAkun({ url: "https://p.test", key: "sb_secret_x", email: "admin@x.id", jalankan: true, ambil: p.ambil });
  const put = p.kirim.filter((k) => k.method === "PUT");
  assert.equal(put.length, 1);
  assert.equal(put[0].url, "https://p.test/auth/v1/admin/users/u2");
  assert.deepEqual(JSON.parse(put[0].body), { password: h.sandi });
  assert.ok(h.sandi.length >= 12);
});

test("pulihkanAkun: sb_secret_ hanya di apikey, JWT lama juga di Authorization", async () => {
  for (const [key, auth] of [["sb_secret_x", undefined], ["eyJ.a.b", "Bearer eyJ.a.b"]]) {
    const p = projectPalsu();
    await pulihkanAkun({ url: "https://p.test", key, email: "admin@x.id", ambil: p.ambil });
    assert.equal(p.kirim[0].headers.apikey, key);
    assert.equal(p.kirim[0].headers.Authorization, auth);
  }
});

test("pulihkanAkun: email tidak dikenal berhenti tanpa mengubah", async () => {
  const p = projectPalsu();
  await assert.rejects(
    pulihkanAkun({ url: "https://p.test", key: "k", email: "siapa@x.id", jalankan: true, ambil: p.ambil }),
    /Tidak ada akun/,
  );
  assert.ok(p.kirim.every((k) => k.method === "GET"));
});

