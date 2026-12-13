import { readFileSync, existsSync, statSync } from "node:fs";
import { join, dirname, resolve } from "node:path";

const ROOT = "/Users/vincent/workspace/16_AI/rea";
const files = process.argv.slice(2);

const anchor = /(?:^|[\s(`（])((?:src|scripts|tests|docs|native|\.github|website|licenses)\/[A-Za-z0-9_./-]+\.(?:ts|mjs|cjs|js|json|py|md|yml|toml|txt)):(\d+)(?:-\d+)?/gu;
const problems = [];
let total = 0;

for (const rel of files) {
  const path = resolve(ROOT, rel);
  const content = readFileSync(path, "utf8");
  const lines = content.split("\n");
  for (let i = 0; i < lines.length; i += 1) {
    for (const match of lines[i].matchAll(anchor)) {
      const target = match[1];
      const line = Number(match[2]);
      total += 1;
      const abs = join(ROOT, target);
      if (!existsSync(abs) || !statSync(abs).isFile()) {
        problems.push(`${rel}:${i + 1} MISSING TARGET ${target}`);
        continue;
      }
      const targetLines = readFileSync(abs, "utf8").split("\n");
      if (line < 1 || line > targetLines.length) {
        problems.push(`${rel}:${i + 1} OUT OF RANGE ${target}:${line} (file has ${targetLines.length} lines)`);
        continue;
      }
      const text = targetLines[line - 1];
      if (text.trim() === "") {
        problems.push(`${rel}:${i + 1} EMPTY LINE ${target}:${line}`);
      } else if (/^\s*[\]}),;]+\s*$/.test(text)) {
        problems.push(`${rel}:${i + 1} CLOSING-ONLY LINE ${target}:${line} -> ${text.trim()}`);
      }
    }
  }
}

const link = /\]\(([^)#]+?\.md)(?:#[^)]*)?\)/gu;
let links = 0;
const linkProblems = [];
for (const rel of files) {
  const path = resolve(ROOT, rel);
  const content = readFileSync(path, "utf8");
  for (const match of content.matchAll(link)) {
    const target = match[1];
    if (/^https?:/u.test(target)) continue;
    links += 1;
    const abs = resolve(dirname(path), target);
    if (!existsSync(abs)) linkProblems.push(`${rel} BROKEN LINK ${target}`);
  }
}

const LITERAL_TOOL_COUNT = /\b[1-9]\d*(?:,\d{3})*\s+(?:(?:REA|public|MCP|canonical|registered|advertised|available)\s+)*tools\b/giu;
const countProblems = [];
for (const rel of files) {
  const content = readFileSync(resolve(ROOT, rel), "utf8");
  for (const match of content.matchAll(LITERAL_TOOL_COUNT)) {
    if (Number(match[0].split(/\s/u)[0].replaceAll(",", "")) < 10) continue;
    countProblems.push(`${rel}: literal tool count "${match[0]}"`);
  }
}

console.log(`anchors checked: ${total}; problems: ${problems.length}`);
for (const p of problems) console.log("  " + p);
console.log(`links checked: ${links}; broken: ${linkProblems.length}`);
for (const p of linkProblems) console.log("  " + p);
console.log(`literal tool count violations: ${countProblems.length}`);
for (const p of countProblems) console.log("  " + p);
