import { readFileSync } from "node:fs";
import { join } from "node:path";
const ROOT = "/Users/vincent/workspace/16_AI/rea";
const anchor = /(?:^|[\s(`（])((?:src|scripts|tests|docs|native|\.github|website|licenses)\/[A-Za-z0-9_./-]+\.(?:ts|mjs|cjs|js|json|py|md|yml|toml|txt)):(\d+)(?:-\d+)?/gu;
const [rel, ...rest] = process.argv.slice(2);
const skip = new Set(rest);
const content = readFileSync(join(ROOT, rel), "utf8").split("\n");
for (let i = 0; i < content.length; i += 1) {
  for (const m of content[i].matchAll(anchor)) {
    if (skip.has(m[1])) continue;
    const target = readFileSync(join(ROOT, m[1]), "utf8").split("\n");
    console.log(`## ${rel}:${i + 1} -> ${m[1]}:${m[2]}`);
    console.log(target[Number(m[2]) - 1].trim());
  }
}
