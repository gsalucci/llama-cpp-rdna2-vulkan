#!/usr/bin/env node
// harness/match-answers.ts — the rehearsal gate's known-answer matcher.
// Reads the frozen prompt set (harness/known-answers/prompts.tsv) and the raw
// answers the box body wrote (m4-answers.jsonl, one {id, answer} per prompt),
// applies the matching rule at prompts.tsv:24-25 literally, prints a per-prompt
// table, and exits 0 only if every prompt passes.
//
// The rule (prompts.tsv:24-25): trim, then case-insensitive; a numeric expected
// answer may carry surrounding text only if the number appears exactly (as a
// whole token — expected 391 must NOT match answer 3910, so a bare substring
// test is forbidden). A text expected answer must equal exactly (trimmed,
// case-insensitive). No Python, no dependencies. Run: node harness/match-answers.ts
//
// Usage: node harness/match-answers.ts [answers.jsonl]
//   answers.jsonl defaults to harness/known-answers/m4-answers.jsonl.
import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const ROOT = join(dirname(fileURLToPath(import.meta.url)), "..");
const PROMPTS = join(ROOT, "harness", "known-answers", "prompts.tsv");
const ANSWERS = process.argv[2]
    ? process.argv[2]
    : join(ROOT, "harness", "known-answers", "m4-answers.jsonl");

interface Prompt {
    id: string;
    category: string;
    kind: string;
    input: string;
    expected: string;
}

// A prompt id looks like KA-01: alphanumerics, a dash, then alphanumerics.
// Only lines with a prompt-shaped id and 5 tab-separated fields are prompts;
// the Notes section (dash bullets and free text) and comments are skipped.
const PROMPT_ID = /^[A-Za-z0-9]+-[A-Za-z0-9]+$/;

// Parse prompts.tsv: tab-separated id, category, kind, input, expected.
function loadPrompts(file: string): Prompt[] {
    const lines = readFileSync(file, "utf8").split("\n");
    const out: Prompt[] = [];
    for (const line of lines) {
        const parts = line.split("\t");
        if (parts.length < 5 || !PROMPT_ID.test(parts[0])) continue;
        out.push({ id: parts[0], category: parts[1], kind: parts[2], input: parts[3], expected: parts[4] });
    }
    if (out.length === 0) throw new Error(`prompts.tsv: no prompt lines parsed from ${file}`);
    return out;
}

// Parse m4-answers.jsonl: one JSON object per line, {id, answer}.
function loadAnswers(file: string): Map<string, string> {
    const text = readFileSync(file, "utf8");
    const out = new Map<string, string>();
    let lineNo = 0;
    for (const line of text.split("\n")) {
        lineNo++;
        if (line.trim() === "") continue;
        let obj: { id?: string; answer?: string };
        try {
            obj = JSON.parse(line);
        } catch {
            throw new Error(`m4-answers.jsonl line ${lineNo}: not valid JSON`);
        }
        if (typeof obj.id !== "string" || typeof obj.answer !== "string") {
            throw new Error(`m4-answers.jsonl line ${lineNo}: expected {id: string, answer: string}`);
        }
        out.set(obj.id, obj.answer);
    }
    return out;
}

const NUMERIC = /^-?\d+(\.\d+)?$/;

// The matching rule (prompts.tsv:24-25). A numeric expected answer may carry
// surrounding text, but the number must appear exactly: bounded by start/end or
// a character that is not a digit or a dot, so 391 does not match 3910 and
// 4.7182 does not match 4.71820 or 14.7182. A text expected answer must equal
// exactly after trimming and lowercasing.
function matches(expected: string, answer: string): boolean {
    const exp = expected.trim();
    const ans = answer.trim();
    if (NUMERIC.test(exp)) {
        const escaped = exp.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
        const re = new RegExp(`(^|[^0-9.])${escaped}($|[^0-9.])`);
        return re.test(ans);
    }
    return ans.toLowerCase() === exp.toLowerCase();
}

const prompts = loadPrompts(PROMPTS);
const answers = loadAnswers(ANSWERS);

let pass = 0;
let fail = 0;
const rows: string[] = [];
for (const p of prompts) {
    if (!answers.has(p.id)) {
        rows.push(`FAIL ${p.id}  [${p.category}]  no answer recorded (expected ${JSON.stringify(p.expected)})`);
        fail++;
        continue;
    }
    const raw = answers.get(p.id) as string;
    const ok = matches(p.expected, raw);
    rows.push(`${ok ? "PASS" : "FAIL"} ${p.id}  [${p.category}]  expected ${JSON.stringify(p.expected)}  answer ${JSON.stringify(raw)}`);
    if (ok) pass++; else fail++;
}

for (const r of rows) console.log(r);
console.log(`matched: ${pass}/${prompts.length} prompts; ${fail} failed`);
if (fail > 0) {
    console.error("match-answers: FAIL");
    process.exit(1);
}
console.log("match-answers: PASS — every known-answer prompt matched");
process.exit(0);