import assert from "node:assert/strict";
import { mkdtempSync, readFileSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import test from "node:test";
import { fileURLToPath } from "node:url";

import {
  MODUL, bacaArgumen, bacaEnv, bacaMinimumModul, bacaVersi, buatManifest, cariRahasia,
  namaApk, offsetAbi, pilihApk, refDariUrl, urlAset,
} from "../terbit_update.mjs";

const akar = join(dirname(fileURLToPath(import.meta.url)), "..", "..");
const versi = { nama: "1.0.5", kode: 2010 };
const sha = "a".repeat(64);

test("versi dari pubspec", () => {
  assert.deepEqual(bacaVersi("name: x\nversion: 1.0.4+2005\n"), { nama: "1.0.4", kode: 2005 });
  assert.throws(() => bacaVersi("version: 1.0\n"));
  assert.deepEqual(bacaVersi(readFileSync(join(akar, "pubspec.yaml"), "utf8")).nama.split(".").length, 3);
});

test("ref klien dari SUPABASE_URL dan .env", () => {
  assert.equal(refDariUrl("https://dtruttjnezblhotkjfxm.supabase.co"), "dtruttjnezblhotkjfxm");
  assert.equal(refDariUrl("tidak url"), null);
  assert.equal(bacaEnv("A=1\n# x\nB = \"dua\"\n").B, "dua");
});

test("kunci modul skrip = moduleLabels aplikasi", () => {
  const dart = readFileSync(join(akar, "lib", "core", "update", "app_update.dart"), "utf8");
  const blok = dart.match(/const Map<String, String> moduleLabels = \{([\s\S]*?)\};/)[1];
  const kunci = [...blok.matchAll(/'([a-z_]+)':/g)].map((m) => m[1]);
  assert.deepEqual(kunci, MODUL);
});

test("minimum modul", () => {
  assert.deepEqual(bacaMinimumModul("qurban=1.0.5+2010, kas=1.0.4+2005"), {
    qurban: { code: 2010, name: "1.0.5" }, kas: { code: 2005, name: "1.0.4" },
  });
  assert.deepEqual(bacaMinimumModul(undefined), {});
  assert.throws(() => bacaMinimumModul("zakat=1.0.5+2010"), /tidak dikenal/);
  assert.throws(() => bacaMinimumModul("qurban=2010"), /tulis/);
});

test("manifest: bentuk yang dibaca aplikasi & batas versi", () => {
  const m = buatManifest({
    repo: "o/r", ref: "abc", versi, berkas: namaApk("abc", versi), sha256: sha, size: 10,
    catatan: "x", minVersi: "2005", minModul: { qurban: { code: 2010, name: "1.0.5" } },
  });
  assert.equal(m.url, "https://github.com/o/r/releases/download/klien-abc/masjid-abc-v1.0.5-2010.apk");
  assert.equal(m.version_code, 2010);
  assert.equal(m.min_version_code, 2005);
  assert.equal(urlAset("o/r", "abc", "a b.apk").endsWith("a%20b.apk"), true);
  const dasar = { repo: "o/r", ref: "abc", versi, berkas: "a.apk", sha256: sha, size: 1, minModul: {} };
  assert.throws(() => buatManifest({ ...dasar, minVersi: "9999" }), /lebih tinggi/);
  assert.throws(() => buatManifest({ ...dasar, minModul: { kas: { code: 9999, name: "x" } } }), /lebih tinggi/);
});

test("pemindai rahasia: anon lolos, service_role & token tertangkap", () => {
  const jwt = (role) =>
    ["eyJhbGciOiJIUzI1NiJ9", Buffer.from(JSON.stringify({ role })).toString("base64url"), "c2lnbmF0dXJlLWxhbmdrYXA"].join(".");
  assert.deepEqual(cariRahasia(`x ${jwt("anon")} y`), []);
  assert.deepEqual(cariRahasia(`x ${jwt("service_role")}`), ["JWT service_role"]);
  assert.deepEqual(cariRahasia("github" + "_pat_" + "A".repeat(30)), ["token GitHub"]);
});

test("argumen", () => {
  assert.deepEqual(bacaArgumen(["--klien", "abc", "--jalankan"]), { jalankan: true, tarik: false, klien: "abc" });
  assert.throws(() => bacaArgumen(["--klien"]), /butuh nilai/);
  assert.throws(() => bacaArgumen(["--aneh"]), /tidak dikenal/);
});

test("offset ABI versionCode untuk APK split-per-abi", () => {
  assert.equal(offsetAbi("x/app-release.apk"), 0);
  assert.equal(offsetAbi("x/app-arm64-v8a-release.apk"), 2000);
  assert.equal(offsetAbi("app-armeabi-v7a-release.apk"), 1000);
  assert.equal(offsetAbi("app-x86_64-release.apk"), 4000);
  assert.equal(offsetAbi("lain.apk"), 0);
  assert.equal(offsetAbi("dist/x/masjid-al-althaf-1.0.6_2007-arm64-v8a.apk"), 2000);
  assert.equal(offsetAbi("masjid-x-1.0.6_2007-armeabi-v7a.apk"), 1000);
});

test("pilihApk menolak menebak saat universal dan split arm64 sama-sama ada", () => {
  const d = mkdtempSync(join(tmpdir(), "apk-"));
  assert.equal(pilihApk(d), undefined);
  writeFileSync(join(d, "app-release.apk"), "u");
  assert.equal(pilihApk(d), join(d, "app-release.apk"));
  writeFileSync(join(d, "app-arm64-v8a-release.apk"), "a");
  assert.throws(() => pilihApk(d), /--apk/);
});

test("pemindai menangkap kunci sb_secret_", () => {
  assert.ok(cariRahasia("x sb_secret_" + "A".repeat(30) + " y").length > 0);
});
