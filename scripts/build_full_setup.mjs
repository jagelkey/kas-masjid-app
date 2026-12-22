// Regenerates supabase/full_setup.sql from supabase/migrations/*.sql (sorted
// by filename = apply order). Run after adding a migration:
//   node scripts/build_full_setup.mjs
// Pass --check to fail (exit 1) when the committed file is stale (CI).
import { readFileSync, readdirSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const root = join(dirname(fileURLToPath(import.meta.url)), "..");
const dir = join(root, "supabase", "migrations");
const files = readdirSync(dir).filter((f) => f.endsWith(".sql")).sort();

let out =
  "-- =====================================================================\n" +
  "-- supabase/full_setup.sql — GENERATED, DO NOT EDIT BY HAND.\n" +
  "-- Concatenation of every supabase/migrations/*.sql in filename order.\n" +
  "-- Each migration is idempotent, so this is safe on a NEW project and on\n" +
  "-- an EXISTING one (it never rolls back later security fixes).\n" +
  "-- Regenerate: node scripts/build_full_setup.mjs\n" +
  "-- =====================================================================\n";
for (const f of files) {
  const sql = readFileSync(join(dir, f), "utf8").replace(/\r\n/g, "\n").trimEnd();
  out += `\n\n-- ---------------------------------------------------------------------\n-- ${f}\n-- ---------------------------------------------------------------------\n\n${sql}\n`;
}

const target = join(root, "supabase", "full_setup.sql");
if (process.argv.includes("--check")) {
  const current = readFileSync(target, "utf8").replace(/\r\n/g, "\n");
  if (current !== out) {
    console.error("supabase/full_setup.sql is stale: run node scripts/build_full_setup.mjs");
    process.exit(1);
  }
  console.log("supabase/full_setup.sql is up to date");
} else {
  writeFileSync(target, out);
  console.log(`Wrote supabase/full_setup.sql from ${files.length} migrations`);
}
