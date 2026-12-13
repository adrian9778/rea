#!/usr/bin/env node
// Existence check for repo paths cited in backticks inside prose docs.
import { existsSync, readFileSync } from "node:fs";

// Outputs a fresh checkout does not have until a command generates them.
const GENERATED_PREFIXES = [
  "dist/", "dist-native/", "skills/", "node_modules/", ".cache/", ".turbo/",
  "docs/public/", "docs/verification/", "docs/.vitepress/cache/",
  "docs/.vitepress/dist/", "native/windows/build/", "reports/", "website/",
  "/var/", "/opt/", "/tmp/", "/usr/", "~/", "$", "{",
];
// Paths a doc describes as living outside this repository. Listed, not hidden.
const EXTERNAL_PATH_REASONS = [
  [/^\.[a-z][a-z0-9-]*(\/[a-z0-9-]+)*\/(mcp\.json|settings\.json|config\.toml|opencode\.json)$/,
    "registration target written by rea mcp add into the user's home or project"],
  [/^\$[A-Z_]+\/.+$/, "path under an environment variable the caller sets"],
  [/^turbo\/package\.json$/, "resolved from an installed turbo package, not a repo file"],
];
const CHECKED_EXTENSIONS = /\.(md|mjs|cjs|ts|py|json|yml|yaml|sh|rs|c|cc|h|hpp|cs|java|swift|groovy|toml|exe|node|nvmrc|npmrc)$/;

const seen = new Map();
for (const file of process.argv.slice(2)) {
  for (const match of readFileSync(file, "utf8").matchAll(/`([^`\n]+)`/g)) {
    const path = match[1].trim().replace(/:\d+(-\d+)?$/, "").replace(/\s*\(\d+\s*行\)$/, "");
    if (!path.includes("/") || !CHECKED_EXTENSIONS.test(path)) continue;
    if (GENERATED_PREFIXES.some((prefix) => path.startsWith(prefix))) continue;
    if (/[\u4e00-\u9fff\s<>()|*?]/.test(path)) continue;
    if (!seen.has(path)) seen.set(path, new Set());
    seen.get(path).add(file);
  }
}

let missing = 0;
let external = 0;
for (const [path, where] of [...seen].sort()) {
  if (existsSync(path)) continue;
  const reason = EXTERNAL_PATH_REASONS.find(([pattern]) => pattern.test(path));
  if (reason === undefined) {
    missing += 1;
    console.log(`MISSING ${path}  <- ${[...where].join(", ")}`);
    continue;
  }
  external += 1;
  console.log(`EXTERNAL ${path}  (${reason[1]})`);
}
console.log(`paths checked: ${seen.size}; missing: ${missing}; listed external: ${external}`);
process.exitCode = missing === 0 ? 0 : 1;
