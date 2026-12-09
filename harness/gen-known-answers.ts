#!/usr/bin/env node
// harness/gen-known-answers.ts — generates the frozen known-answer artifacts:
//   harness/known-answers/images/heron-7421.bmp   (white 640x200, black "HERON 7421")
//   harness/known-answers/images/otter-3094.bmp   (black 640x200, white "OTTER 3094")
//   harness/known-answers/long-01.txt / long-02.txt (long prompts with a fact buried at ~50% depth)
// Deterministic: no randomness, no clock. BMP (uncompressed, stb_image-readable), 5x7 bitmap font scaled 4x.
// No Python, no dependencies. Run: node harness/gen-known-answers.ts
import { writeFileSync, mkdirSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const ROOT = join(dirname(fileURLToPath(import.meta.url)), "..");
const OUT = join(ROOT, "harness", "known-answers");
const IMG = join(OUT, "images");
mkdirSync(IMG, { recursive: true });

// 5x7 bitmap font, rows top-to-bottom, 1 = ink. Only glyphs used by the two texts.
const FONT: Record<string, number[]> = {
  H: [0x11, 0x11, 0x11, 0x1f, 0x11, 0x11, 0x11],
  E: [0x1f, 0x10, 0x1e, 0x10, 0x10, 0x10, 0x1f],
  R: [0x1e, 0x11, 0x1e, 0x14, 0x12, 0x11, 0x10],
  O: [0x0e, 0x11, 0x11, 0x11, 0x11, 0x11, 0x0e],
  N: [0x11, 0x19, 0x15, 0x13, 0x11, 0x11, 0x11],
  " ": [0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00],
  "7": [0x1f, 0x01, 0x02, 0x04, 0x08, 0x08, 0x08],
  "4": [0x02, 0x06, 0x0a, 0x12, 0x1f, 0x02, 0x02],
  "2": [0x0e, 0x11, 0x01, 0x02, 0x04, 0x08, 0x1f],
  "1": [0x04, 0x0c, 0x04, 0x04, 0x04, 0x04, 0x0e],
  T: [0x1f, 0x04, 0x04, 0x04, 0x04, 0x04, 0x04],
  "3": [0x1f, 0x02, 0x04, 0x02, 0x01, 0x11, 0x0e],
  "0": [0x0e, 0x11, 0x13, 0x15, 0x19, 0x11, 0x0e],
  "9": [0x0e, 0x11, 0x11, 0x0f, 0x01, 0x02, 0x0c],
};
const GW = 5, GH = 7, SCALE = 4; // glyph cell 20x28 px

function bmp(width: number, height: number, bg: [number, number, number], fg: [number, number, number], text: string): Buffer {
  // rows bottom-up, BGR, padded to 4 bytes
  const rowLen = width * 3;
  const pad = (4 - (rowLen % 4)) % 4;
  const px = Buffer.alloc((rowLen + pad) * height, 0);
  for (let y = 0; y < height; y++)
    for (let x = 0; x < width; x++) {
      const o = y * (rowLen + pad) + x * 3;
      px[o] = bg[0]; px[o + 1] = bg[1]; px[o + 2] = bg[2];
    }
  // center text
  const textW = text.length * (GW + 1) * SCALE - SCALE;
  const ox = Math.floor((width - textW) / 2);
  const oy = Math.floor((height - GH * SCALE) / 2);
  for (let ci = 0; ci < text.length; ci++) {
    const g = FONT[text[ci]];
    if (!g) throw new Error(`missing glyph ${JSON.stringify(text[ci])}`);
    for (let gy = 0; gy < GH; gy++)
      for (let gx = 0; gx < GW; gx++) {
        if (!((g[gy] >> (GW - 1 - gx)) & 1)) continue;
        for (let sy = 0; sy < SCALE; sy++)
          for (let sx = 0; sx < SCALE; sx++) {
            const x = ox + ci * (GW + 1) * SCALE + gx * SCALE + sx;
            const y = oy + gy * SCALE + sy; // top-down drawing; BMP rows are bottom-up below
            const by = height - 1 - y;
            const o = by * (rowLen + pad) + x * 3;
            px[o] = fg[0]; px[o + 1] = fg[1]; px[o + 2] = fg[2];
          }
      }
  }
  const header = Buffer.alloc(54);
  header.write("BM", 0, "ascii");
  header.writeUInt32LE(54 + px.length, 4);
  header.writeUInt32LE(0, 8);
  header.writeUInt32LE(54, 10);
  header.writeUInt32LE(40, 14); // BITMAPINFOHEADER
  header.writeInt32LE(width, 18);
  header.writeInt32LE(height, 22);
  header.writeUInt16LE(1, 26);
  header.writeUInt16LE(24, 28);
  header.writeUInt32LE(0, 30);
  header.writeUInt32LE(px.length, 34);
  return Buffer.concat([header, px]);
}

writeFileSync(join(IMG, "heron-7421.bmp"), bmp(640, 200, [255, 255, 255], [0, 0, 0], "HERON 7421"));
writeFileSync(join(IMG, "otter-3094.bmp"), bmp(640, 200, [0, 0, 0], [255, 255, 255], "OTTER 3094"));

// Long prompts: deterministic filler; fact buried at ~50% depth.
function filler(n: number, seedWord: string): string {
  const out: string[] = [];
  const base = `Section note ${seedWord}: routine telemetry from the render farm was archived overnight. `;
  for (let i = 1; i <= n; i++) out.push(`${base}(entry ${i})`.repeat(3));
  return out.join("\n");
}
const long1 = [
  filler(40, "alpha"),
  "MAINTENANCE LOG: valve torque spec is 84 Nm. Do not exceed.",
  filler(40, "beta"),
].join("\n\n");
const long2 = [
  filler(40, "gamma"),
  "CALIBRATION RECORD: the reference constant is 4.7182 at 20 degrees C.",
  filler(40, "delta"),
].join("\n\n");
writeFileSync(join(OUT, "long-01.txt"), long1);
writeFileSync(join(OUT, "long-02.txt"), long2);
console.log("wrote heron-7421.bmp, otter-3094.bmp, long-01.txt, long-02.txt under harness/known-answers/");