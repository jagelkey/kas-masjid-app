import test from "node:test";
import assert from "node:assert/strict";
import {
  anonKeyDari, apkLama, argsAman, storeFileDari, urutApk, dartDefines, formatEnv, genPassword, parseArgs, parseEnv, refDariOutput, validSlug, vercelConfig,
} from "../client.mjs";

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
