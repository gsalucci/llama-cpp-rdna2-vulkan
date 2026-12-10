// harness/gguf.ts — GGUF header reader, model-parameter loader, and weight table,
// shared by harness/memplan.ts (memory plan, milestone 3) and harness/project.ts
// (speed projection, milestone 6). One parser, one source of truth: the memory plan
// and the projection must read the same model facts or they drift apart.
//
// Layout per ggml/src/gguf.cpp: magic, version, tensor_count, kv_count, then the
// KV array, then the tensor info array (name, ndim, dims, type, offset).
//
// Run by node's type stripping (node harness/memplan.ts imports this); no build step.

import * as fs from "node:fs";

// ---------------------------------------------------------------- ggml types
// Type ids: ggml/include/ggml.h:219-263. blck_size/type_size: the struct
// definitions in ggml/src/ggml-common.h:180-460 and the table in
// ggml/src/ggml.c:641. ggml_row_size = type_size*ne/blck_size (ggml.c:1360).
export const TYPES: Record<number, { name: string; blck: number; size: number }> = {
    0:  { name: "f32",     blck: 1,   size: 4 },
    1:  { name: "f16",     blck: 1,   size: 2 },
    2:  { name: "q4_0",    blck: 32,  size: 18 },
    3:  { name: "q4_1",    blck: 32,  size: 20 },
    6:  { name: "q5_0",    blck: 32,  size: 22 },
    7:  { name: "q5_1",    blck: 32,  size: 24 },
    8:  { name: "q8_0",    blck: 32,  size: 34 },
    9:  { name: "q8_1",    blck: 32,  size: 36 },
    10: { name: "q2_K",    blck: 256, size: 84 },
    11: { name: "q3_K",    blck: 256, size: 110 },
    12: { name: "q4_K",    blck: 256, size: 144 },
    13: { name: "q5_K",    blck: 256, size: 176 },
    14: { name: "q6_K",    blck: 256, size: 210 },
    15: { name: "q8_K",    blck: 256, size: 292 },
    16: { name: "iq2_xxs", blck: 256, size: 66 },
    17: { name: "iq2_xs",  blck: 256, size: 74 },
    18: { name: "iq3_xxs", blck: 256, size: 98 },
    19: { name: "iq1_s",   blck: 256, size: 50 },
    20: { name: "iq4_nl",  blck: 32,  size: 18 },
    21: { name: "iq3_s",   blck: 256, size: 110 },
    22: { name: "iq2_s",   blck: 256, size: 82 },
    23: { name: "iq4_xs",  blck: 256, size: 136 },
    24: { name: "i8",      blck: 1,   size: 1 },
    25: { name: "i16",     blck: 1,   size: 2 },
    26: { name: "i32",     blck: 1,   size: 4 },
    27: { name: "i64",     blck: 1,   size: 8 },
    28: { name: "f64",     blck: 1,   size: 8 },
    29: { name: "iq1_m",   blck: 256, size: 56 },
    30: { name: "bf16",    blck: 1,   size: 2 },
    34: { name: "tq1_0",   blck: 256, size: 54 },
    35: { name: "tq2_0",   blck: 256, size: 66 },
    39: { name: "mxfp4",   blck: 32,  size: 17 },
    40: { name: "nvfp4",   blck: 64,  size: 36 },
    41: { name: "q1_0",    blck: 128, size: 18 },
    42: { name: "q2_0",    blck: 64,  size: 18 },
    43: { name: "f8_e4m3", blck: 1,   size: 1 },
};

export function rowBytes(type: number, ne0: number): number {
    const t = TYPES[type];
    if (!t) throw new Error(`unknown ggml type ${type}`);
    if (ne0 % t.blck !== 0) throw new Error(`row length ${ne0} not a multiple of block ${t.blck} for ${t.name}`);
    return t.size * ne0 / t.blck;
}

export function tensorBytes(dims: bigint[], type: number): number {
    let rest = 1;
    for (let i = 1; i < dims.length; i++) rest *= Number(dims[i]);
    return rowBytes(type, Number(dims[0])) * rest;
}

// ---------------------------------------------------------------- GGUF reader
export type Kv = Map<string, unknown>;
export interface TensorInfo { name: string; dims: bigint[]; type: number; offset: number }

export function parseGguf(file: string): { kv: Kv; tensors: TensorInfo[]; fileSize: number } {
    const fileSize = fs.statSync(file).size;
    let cap = 16 * 1024 * 1024;
    for (;;) {
        const buf = Buffer.alloc(Math.min(cap, fileSize));
        const fd = fs.openSync(file, "r");
        try { fs.readSync(fd, buf, 0, buf.length, 0); } finally { fs.closeSync(fd); }
        if (buf.readUInt32LE(0) !== 0x46554747) throw new Error(`${file}: not a GGUF file`);
        const version = buf.readUInt32LE(4);
        if (version < 2 || version > 3) throw new Error(`${file}: GGUF version ${version} unsupported`);
        const tensorCount = Number(buf.readBigUInt64LE(8));
        const kvCount = Number(buf.readBigUInt64LE(16));
        let pos = 24;
        const kv: Kv = new Map();
        try {
            for (let i = 0; i < kvCount; i++) {
                const [key, p] = readString(buf, pos);
                const vtype = buf.readUInt32LE(p);
                const [val, p2] = readValue(buf, p + 4, vtype);
                kv.set(key, val);
                pos = p2;
            }
            const tensors: TensorInfo[] = [];
            for (let i = 0; i < tensorCount; i++) {
                const [name, p] = readString(buf, pos);
                const ndim = buf.readUInt32LE(p);
                let q = p + 4;
                const dims: bigint[] = [];
                for (let d = 0; d < ndim; d++) { dims.push(buf.readBigUInt64LE(q)); q += 8; }
                const type = buf.readUInt32LE(q); q += 4;
                const offset = Number(buf.readBigUInt64LE(q)); q += 8;
                tensors.push({ name, dims, type, offset });
                pos = q;
            }
            return { kv, tensors, fileSize };
        } catch (e) {
            // header larger than the read window: grow and retry
            if (process.env.MEMPLAN_DEBUG) console.error(`parse attempt at cap ${cap}: ${(e as Error).message}`);
            if (cap >= fileSize) throw new Error(`${file}: header parse failed within ${fileSize} bytes (last error: ${(e as Error).message})`);
            cap *= 2;
        }
    }
}

function readString(buf: Buffer, p: number): [string, number] {
    const len = Number(buf.readBigUInt64LE(p));
    if (p + 8 + len > buf.length) throw new Error("string truncated");
    return [buf.toString("utf8", p + 8, p + 8 + len), p + 8 + len];
}

// KV value types: ggml/include/gguf.h:54-69.
function readValue(buf: Buffer, p: number, type: number): [unknown, number] {
    switch (type) {
        case 0: return [buf[p], p + 1];
        case 1: return [buf.readInt8(p), p + 1];
        case 2: return [buf.readUInt16LE(p), p + 2];
        case 3: return [buf.readInt16LE(p), p + 2];
        case 4: return [buf.readUInt32LE(p), p + 4];
        case 5: return [buf.readInt32LE(p), p + 4];
        case 6: return [buf.readFloatLE(p), p + 4];
        case 7: return [buf[p] !== 0, p + 1];
        case 8: return readString(buf, p);
        case 9: {
            let q = p;
            const etype = buf.readUInt32LE(q); q += 4;
            const n = Number(buf.readBigUInt64LE(q)); q += 8;
            const out: unknown[] = [];
            for (let i = 0; i < n; i++) {
                const [v, q2] = readValue(buf, q, etype);
                out.push(v); q = q2;
            }
            return [out, q];
        }
        case 10: return [Number(buf.readBigUInt64LE(p)), p + 8];
        case 11: return [Number(buf.readBigInt64LE(p)), p + 8];
        case 12: return [buf.readDoubleLE(p), p + 8];
        default: throw new Error(`unknown KV value type ${type}`);
    }
}

// ---------------------------------------------------------------- model params
// Key names: src/llama-arch.cpp (LLM_KV_* tables). Hyperparameter loading for
// qwen4exp: src/models/qwen4exp.cpp:26-173 and the generic loader
// src/llama-model.cpp:1643-1772.
export interface ModelParams {
    arch: string;
    blockCount: number;      // n_layer_all, includes the MTP block
    nextn: number;           // n_layer_nextn (MTP blocks)
    nLayer: number;          // trunk layers = blockCount - nextn
    headK: number;           // n_embd_head_k_full, per attention head
    headV: number;           // n_embd_head_v_full
    headKv: number;          // n_head_kv (attention layers)
    recurrent: boolean[];    // per trunk layer: recurrent (no attention cache)
    indexerHeadSize: number; // attention.indexer.key_length
    kpool: number;           // single compress ratio shared by QSA layers
    kpoolRow: number;        // raw key | pooled key, fixed at 2 (qwen4exp.cpp:81)
    ssmConv: number; ssmInner: number; ssmState: number; ssmGroup: number;
    pleLayers: number[]; pleNgram: number; pleHeadsPerNgram: number; pleConv: number;
    hcMult: number;          // hyper_connection.count
    nEmbd: number;           // embedding_length
    nExpert: number;         // expert_count: routed experts per layer (src/llama-arch.cpp:249)
    nExpertUsed: number;     // expert_used_count: experts activated per token (src/llama-arch.cpp:250)
    nExpertShared: number;   // expert_shared_count: always-on shared experts, 0 if none (src/llama-arch.cpp:251)
}

export function loadParams(kv: Kv): ModelParams {
    const p = "qwen4exp.";
    const num = (key: string): number => {
        const v = kv.get(p + key);
        if (typeof v !== "number") throw new Error(`missing or non-scalar ${p + key}`);
        return v;
    };
    const opt = (key: string): number => (typeof kv.get(p + key) === "number" ? num(key) : 0);
    const blockCount = num("block_count");
    const nextn = typeof kv.get(p + "nextn_predict_layers") === "number" ? num("nextn_predict_layers") : 0;
    const nLayer = blockCount - nextn;

    // recurrent layers: array if present, else every (i+1) % interval != 0 layer
    // (src/models/qwen4exp.cpp:152-159)
    let recurrent: boolean[];
    const recArr = kv.get(p + "attention.recurrent_layers");
    if (Array.isArray(recArr)) {
        if (recArr.length < nLayer) throw new Error("recurrent_layers array shorter than n_layer");
        recurrent = (recArr.slice(0, nLayer) as unknown[]).map(v => Boolean(v));
    } else {
        const interval = typeof kv.get(p + "full_attention_interval") === "number" ? num("full_attention_interval") : 4;
        recurrent = [];
        for (let i = 0; i < nLayer; i++) recurrent.push((i + 1) % interval !== 0);
    }

    const headKv = typeof kv.get(p + "attention.head_count_kv") === "number"
        ? num("attention.head_count_kv") : num("attention.head_count");

    // QSA layers share one compress ratio (src/models/qwen4exp.cpp:64-79)
    let kpool = 0;
    const ratios = kv.get(p + "attention.compress_ratios");
    if (Array.isArray(ratios)) {
        for (const r of ratios as unknown[]) {
            const v = Number(r);
            if (v === 0) continue;
            if (kpool !== 0 && v !== kpool) throw new Error("compress ratios are not uniform");
            kpool = v;
        }
    }

    return {
        arch: String(kv.get(p + "architecture") ?? kv.get("general.architecture") ?? ""),
        blockCount, nextn, nLayer,
        headK: num("attention.key_length"),
        headV: num("attention.value_length"),
        headKv,
        recurrent,
        indexerHeadSize: num("attention.indexer.key_length"),
        kpool,
        kpoolRow: 2,
        ssmConv: num("ssm.conv_kernel"), ssmInner: num("ssm.inner_size"),
        ssmState: num("ssm.state_size"), ssmGroup: num("ssm.group_count"),
        pleLayers: Array.isArray(kv.get(p + "ple.layers")) ? (kv.get(p + "ple.layers") as unknown[]).map(Number) : [],
        pleNgram: num("ple.ngram_size"), pleHeadsPerNgram: num("ple.heads_per_ngram"), pleConv: num("ple.conv_kernel"),
        hcMult: num("hyper_connection.count"),
        nEmbd: num("embedding_length"),
        nExpert: opt("expert_count"),
        nExpertUsed: opt("expert_used_count"),
        nExpertShared: opt("expert_shared_count"),
    };
}

// ---------------------------------------------------------------- weight table
// Expert tensor regex: common/common.h:1296 LLM_FFN_EXPS_REGEX.
export const EXPERT_RE = /\.ffn_(up|down|gate|gate_up)_(ch)?exps/;
export const BLK_RE = /^blk\.(\d+)\./;

export interface WeightTable {
    total: number;
    // bytes per layer (last index is the MTP block); split expert / non-expert
    layerExpert: number[];
    layerNonExpert: number[];
    outputSide: number;   // output, output_hc_* — dev_output, GPU when -ngl >= 1
    inputSide: number;    // token_embd — dev_input, always CPU (src/llama-model.cpp:1963-1965)
    unclassified: string[];
}

export function weightTable(tensors: TensorInfo[]): WeightTable {
    const w: WeightTable = { total: 0, layerExpert: [], layerNonExpert: [], outputSide: 0, inputSide: 0, unclassified: [] };
    for (const t of tensors) {
        const b = tensorBytes(t.dims, t.type);
        w.total += b;
        const blk = BLK_RE.exec(t.name);
        if (blk) {
            const il = Number(blk[1]);
            while (w.layerExpert.length <= il) { w.layerExpert.push(0); w.layerNonExpert.push(0); }
            if (EXPERT_RE.test(t.name)) w.layerExpert[il] += b;
            else w.layerNonExpert[il] += b;
        } else if (/^(token_embd|per_layer_token_embd)(\.|$)/.test(t.name)) {
            w.inputSide += b;
        } else if (t.name.startsWith("output") || t.name.startsWith("output_hc")) {
            w.outputSide += b;
        } else {
            w.unclassified.push(t.name);
        }
    }
    return w;
}

// Layer -> device, mirroring src/llama-model.cpp:1949-1953:
// i_gpu_start = max(n_layer_all + 1 - n_gpu_layers, 0); a layer is on GPU when
// i_gpu_start <= il < i_gpu_start + act, act = min(n_gpu_layers, n_layer_all + 1).
export function gpuLayer(il: number, nGpuLayers: number, blockCount: number): boolean {
    const iGpuStart = Math.max(blockCount + 1 - nGpuLayers, 0);
    const act = Math.min(nGpuLayers, blockCount + 1);
    return il >= iGpuStart && il - iGpuStart < act;
}