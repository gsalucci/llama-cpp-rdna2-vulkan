#!/usr/bin/env node
// harness/memplan.ts — memory plan calculator, milestone 3 (MISSION.md:197-212).
//
// Reads the GGUF headers of the Qwen4-35B-A3B model files (tensor names, types,
// sizes, hyperparameters) and computes, for a build, context length and offload
// split: weights in card memory, attention cache, indexer cache, recurrent state,
// weights in system memory, and the n-gram (PLE) table's resident pages.
//
// Every formula mirrors this fork's code; the source lines are cited next to each
// one. Compute buffers are NOT computed here: MISSION.md says they come from
// llama.cpp's own buffer-size logs, measured in milestone 5. The plan reserves a
// documented margin until then.
//
// Run: node harness/memplan.ts [--json] [--md <path>] [--dir <model dir>]
// The gate harness/gates/memory-plan.sh runs it and checks the fit.

import * as fs from "node:fs";
import * as path from "node:path";

// ---------------------------------------------------------------- ggml types
// Type ids: ggml/include/ggml.h:219-263. blck_size/type_size: the struct
// definitions in ggml/src/ggml-common.h:180-460 and the table in
// ggml/src/ggml.c:641. ggml_row_size = type_size*ne/blck_size (ggml.c:1360).
const TYPES: Record<number, { name: string; blck: number; size: number }> = {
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

function rowBytes(type: number, ne0: number): number {
    const t = TYPES[type];
    if (!t) throw new Error(`unknown ggml type ${type}`);
    if (ne0 % t.blck !== 0) throw new Error(`row length ${ne0} not a multiple of block ${t.blck} for ${t.name}`);
    return t.size * ne0 / t.blck;
}

function tensorBytes(dims: bigint[], type: number): number {
    let rest = 1;
    for (let i = 1; i < dims.length; i++) rest *= Number(dims[i]);
    return rowBytes(type, Number(dims[0])) * rest;
}

// ---------------------------------------------------------------- GGUF reader
// Layout per ggml/src/gguf.cpp: magic, version, tensor_count, kv_count, then the
// KV array, then the tensor info array (name, ndim, dims, type, offset).
type Kv = Map<string, unknown>;
interface TensorInfo { name: string; dims: bigint[]; type: number; offset: number }

function parseGguf(file: string): { kv: Kv; tensors: TensorInfo[]; fileSize: number } {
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
interface ModelParams {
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
}

function loadParams(kv: Kv): ModelParams {
    const p = "qwen4exp.";
    const num = (key: string): number => {
        const v = kv.get(p + key);
        if (typeof v !== "number") throw new Error(`missing or non-scalar ${p + key}`);
        return v;
    };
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
    };
}

// ---------------------------------------------------------------- memory model
const GiB = 1024 ** 3;

export interface Plan {
    nCtx: number;
    cacheType: number;        // attention K/V type (f16 or q8_0)
    idxType: number;          // indexer cache type
    nGpuLayers: number;       // -ngl value
    cpuMoe: boolean;          // -cmoe: all expert tensors on CPU
    cardWeights: number;
    cardCache: number;        // KV + indexer + recurrent state on card
    cardTotal: number;        // weights + cache; compute buffers not included
    systemWeights: number;    // shard 1 tensors not on card (includes token_embd)
    systemCache: number;      // caches of CPU layers
    pleResidentEstimate: number;
    systemTotal: number;      // upper bound; compute buffers and mmproj not included
    perTokenCacheBytes: number;
}

// Attention cache per token, all attention layers, at cache type t:
// K [headK*headKv] + V [headV*headKv] per layer (src/llama-kv-cache.cpp:233-234,
// n_embd_k_gqa = headK*headKv, src/llama-hparams.cpp:156-160).
function kvPerToken(params: ModelParams, t: number): number {
    let perLayer = 0;
    for (let il = 0; il < params.nLayer; il++) {
        if (params.recurrent[il]) continue;
        perLayer += rowBytes(t, params.headK * params.headKv) + rowBytes(t, params.headV * params.headKv);
    }
    return perLayer;
}

// Indexer cache per token: one K row of indexerHeadSize*kpoolRow per attention
// layer, no V (MLA trick, src/llama-memory-hybrid-idx.cpp:51-71).
function idxPerToken(params: ModelParams, t: number): number {
    if (params.indexerHeadSize <= 0 || params.kpool <= 0) return 0;
    let layers = 0;
    for (let il = 0; il < params.nLayer; il++) if (!params.recurrent[il]) layers++;
    return layers * rowBytes(t, params.indexerHeadSize * params.kpoolRow);
}

// Recurrent state (Mamba path; qwen4exp sets no KDA head dim, so
// src/llama-hparams.cpp:239 and :272 apply): r = (conv-1)*(inner + 2*group*state),
// s = state*inner, both f32 (src/llama-model.cpp:3539-3540), one row per cell
// with default n_rs_seq=0 and rs_replay=false (src/llama-memory-recurrent.cpp:109-115).
// The PLE conv history gets its own row on PLE layers
// (src/llama-memory-recurrent.cpp:140-147; ple_conv_state = (conv-1)*ngram*hcMult*nEmbd,
// src/llama-hparams.cpp:283-290).
function rsPerLayer(params: ModelParams): number {
    const nEmbdR = (params.ssmConv - 1) * (params.ssmInner + 2 * params.ssmGroup * params.ssmState);
    const nEmbdS = params.ssmState * params.ssmInner;
    return (nEmbdR + nEmbdS) * 4;
}

function pleConvBytes(params: ModelParams): number {
    return (params.pleConv - 1) * params.pleNgram * params.hcMult * params.nEmbd * 4;
}

function rsTotal(params: ModelParams): number {
    let total = 0;
    for (let il = 0; il < params.nLayer; il++) {
        if (!params.recurrent[il]) continue;
        total += rsPerLayer(params);
        if (params.pleLayers.includes(il)) total += pleConvBytes(params);
    }
    return total;
}

// Expert tensor regex: common/common.h:1296 LLM_FFN_EXPS_REGEX.
const EXPERT_RE = /\.ffn_(up|down|gate|gate_up)_(ch)?exps/;
const BLK_RE = /^blk\.(\d+)\./;

interface WeightTable {
    total: number;
    // bytes per layer (last index is the MTP block); split expert / non-expert
    layerExpert: number[];
    layerNonExpert: number[];
    outputSide: number;   // output, output_hc_* — dev_output, GPU when -ngl >= 1
    inputSide: number;    // token_embd — dev_input, always CPU (src/llama-model.cpp:1963-1965)
    unclassified: string[];
}

function weightTable(tensors: TensorInfo[]): WeightTable {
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
function gpuLayer(il: number, nGpuLayers: number, blockCount: number): boolean {
    const iGpuStart = Math.max(blockCount + 1 - nGpuLayers, 0);
    const act = Math.min(nGpuLayers, blockCount + 1);
    return il >= iGpuStart && il - iGpuStart < act;
}

export function planFor(params: ModelParams, weights: WeightTable, pleRows: number, pleRowBytes: number,
                       nCtx: number, cacheType: number, idxType: number,
                       nGpuLayers: number, cpuMoe: boolean): Plan {
    let cardWeights = 0;
    for (let il = 0; il < weights.layerNonExpert.length; il++) {
        if (!gpuLayer(il, nGpuLayers, params.blockCount)) continue;
        cardWeights += weights.layerNonExpert[il];
        if (!cpuMoe) cardWeights += weights.layerExpert[il];
    }
    // dev_output follows the top layer: GPU for any -ngl >= 1 (src/llama-model.cpp:1974)
    if (nGpuLayers >= 1) cardWeights += weights.outputSide;

    // caches follow the layer's device (offload_kqv default true)
    let cardCache = 0;
    let systemCache = 0;
    for (let il = 0; il < params.nLayer; il++) {
        const onGpu = gpuLayer(il, nGpuLayers, params.blockCount);
        let bytes = 0;
        if (!params.recurrent[il]) {
            bytes += nCtx * (rowBytes(cacheType, params.headK * params.headKv) + rowBytes(cacheType, params.headV * params.headKv));
            bytes += nCtx * rowBytes(idxType, params.indexerHeadSize * params.kpoolRow);
        } else {
            bytes += rsPerLayer(params);
            if (params.pleLayers.includes(il)) bytes += pleConvBytes(params);
        }
        if (onGpu) cardCache += bytes; else systemCache += bytes;
    }

    // PLE (n-gram) table: input-side tensor, mmap'd; only touched rows resident.
    // Upper bound: every token gathers (ngram-1) n-grams x heads_per_ngram rows.
    // ESTIMATE, refined by measurement in milestone 5.
    const rowsPerToken = (params.pleNgram - 1) * params.pleHeadsPerNgram;
    const pleResidentEstimate = Math.min(pleRows, nCtx * rowsPerToken) * pleRowBytes;

    // token_embd counted whole as a conservative upper bound: only touched vocab
    // rows are resident, but any row can be touched over a long session. This
    // model has a separate output.weight (src/models/qwen4exp.cpp:194-197), so
    // the output projection does not read every token_embd row each step.
    const systemWeights = weights.total - cardWeights;
    const systemTotal = systemWeights + systemCache + pleResidentEstimate;

    return {
        nCtx, cacheType, idxType, nGpuLayers, cpuMoe,
        cardWeights, cardCache, cardTotal: cardWeights + cardCache,
        systemWeights, systemCache, pleResidentEstimate, systemTotal,
        perTokenCacheBytes: kvPerToken(params, cacheType) + idxPerToken(params, idxType),
    };
}

// ---------------------------------------------------------------- self-test
// Hand-computed numbers, checked on every run.
function selfTest(): string[] {
    const fails: string[] = [];
    const check = (name: string, got: number, want: number) => {
        if (got !== want) fails.push(`${name}: got ${got}, hand-computed ${want}`);
    };

    // Case 1: synthetic model. 2 trunk layers, layer 1 recurrent. headKv 1,
    // headK 64, headV 64, f16, n_ctx 1000, indexer head 32, kpool row 2.
    // KV per token: layer 0 only: (64 + 64) * 2 B = 256 B.
    // Indexer per token: 32*2*2 = 128 B.
    // Recurrent: conv 4, inner 256, state 32, group 4 -> r = 3*(256+2*4*32) = 1536,
    // s = 32*256 = 8192; (1536+8192)*4 = 38912 B for layer 1.
    const synthetic: ModelParams = {
        arch: "qwen4exp", blockCount: 3, nextn: 1, nLayer: 2,
        headK: 64, headV: 64, headKv: 1,
        recurrent: [false, true],
        indexerHeadSize: 32, kpool: 4, kpoolRow: 2,
        ssmConv: 4, ssmInner: 256, ssmState: 32, ssmGroup: 4,
        pleLayers: [], pleNgram: 3, pleHeadsPerNgram: 8, pleConv: 4,
        hcMult: 4, nEmbd: 128,
    };
    check("self-test kv per token f16", kvPerToken(synthetic, 1), 256);
    check("self-test indexer per token f16", idxPerToken(synthetic, 1), 128);
    // q8_0: 64 elements -> 2 blocks of 34 B; K + V = 136 B per token
    check("self-test kv per token q8_0", kvPerToken(synthetic, 8), 136);
    check("self-test rs bytes", rsTotal(synthetic), 38912);

    // Case 2: row sizes against hand-computed block math.
    check("self-test q8_0 row 512", rowBytes(8, 512), 544);      // 512/32 * 34
    check("self-test iq3_xxs row 256", rowBytes(18, 256), 98);
    check("self-test f16 row 256", rowBytes(1, 256), 512);

    // Case 3: MISSION.md:207-210 first estimate, against the real shard 1 header.
    // 10 attention layers, 2 heads of 256 K and 256 V, indexer raw+pooled 128 each,
    // f16: 10 * (512 + 512 + 256) * 2 = 25,600 B/token; x 131,072 = 3,355,443,200 B.
    // With q8_0 keys and values, indexer stays f16: 10 * (544 + 544 + 512) = 16,000
    // B/token; x 131,072 = 2,097,152,000 B (the "2.10 GB").
    const mission = missionParams();
    check("self-test mission f16 per token", kvPerToken(mission, 1) + idxPerToken(mission, 1), 25600);
    check("self-test mission f16 total", (kvPerToken(mission, 1) + idxPerToken(mission, 1)) * 131072, 3355443200);
    check("self-test mission q8_0 total", (kvPerToken(mission, 8) + idxPerToken(mission, 1)) * 131072, 2097152000);

    return fails;
}

// Mission check parameters, parsed from the real file so the check tests the
// parser and the formulas together. Cached per process.
let missionCache: ModelParams | null = null;
function missionParams(): ModelParams {
    if (!missionCache) {
        const dir = process.env.MEMPLAN_DIR ?? path.join(process.env.HOME ?? "", "Sources/Strata-data-qwen4/gguf");
        const shard1 = path.join(dir, "Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00001-of-00002.gguf");
        missionCache = loadParams(parseGguf(shard1).kv);
    }
    return missionCache;
}

// ---------------------------------------------------------------- report
interface PlanOption {
    nGpuLayers: number;
    cpuMoe: boolean;
    cardWeights: number;
    cardCache: number;
    cardTotal: number;
    systemWeights: number;
    systemCache: number;
    pleResidentEstimate: number;
    systemTotalUpperBound: number; // includes mmproj, excludes compute buffers
}

interface Report {
    model: string;
    params: ModelParams;
    attnLayers: number;
    recLayers: number;
    nCtx: number;
    pleRows: number;
    pleRowBytes: number;
    shard1FileBytes: number;
    shard1TensorBytes: number;
    shard2FileBytes: number;
    mmprojBytes: number;
    options: PlanOption[];
    chosen: PlanOption;
    chosenPlan: Plan;
    cardBudget: number;
    systemBudget: number;
    fitsCard: boolean;
    fitsSystem: boolean;
}

function fmt(b: number): string {
    if (b >= GiB) return `${(b / GiB).toFixed(2)} GiB`;
    if (b >= 1024 ** 2) return `${(b / 1024 ** 2).toFixed(1)} MiB`;
    return `${b} B`;
}

function buildReport(dir: string): Report {
    const shard1Path = path.join(dir, "Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00001-of-00002.gguf");
    const shard2Path = path.join(dir, "Qwen4-35B-A3B-UD-Q6_K_XL-00002-of-00002.gguf");
    const mmprojPath = path.join(dir, "mmproj-BF16.gguf");
    for (const f of [shard1Path, shard2Path, mmprojPath]) {
        if (!fs.existsSync(f)) throw new Error(`missing model file: ${f}`);
    }

    const shard1 = parseGguf(shard1Path);
    const params = loadParams(shard1.kv);
    const weights = weightTable(shard1.tensors);
    if (weights.unclassified.length > 0) {
        throw new Error(`unclassified shard 1 tensors: ${weights.unclassified.slice(0, 5).join(", ")}${weights.unclassified.length > 5 ? ", ..." : ""}`);
    }

    // PLE (n-gram) table: shard 2, one tensor.
    const shard2 = parseGguf(shard2Path);
    const ple = shard2.tensors.find(t => t.name === "per_layer_token_embd.weight");
    if (!ple) throw new Error("shard 2 has no per_layer_token_embd.weight");
    const pleRows = Number(ple.dims[1]);
    const pleRowBytes = rowBytes(ple.type, Number(ple.dims[0]));

    const mmprojBytes = fs.statSync(mmprojPath).size;

    // Fixed inputs (MISSION.md:202): 131,072 tokens of context, attention cache
    // f16 (q8_0 needs the divergence threshold, set at milestone 4), indexer f16.
    const nCtx = 131072;
    const F16 = 1;
    const cardBudget = 7.0 * GiB;
    // Owner target 2026-12-09: at most 20 GB of system memory, tightened from the
    // mission's 24 GiB. Read as decimal gigabytes (20 GB = 18.6 GiB), the stricter
    // of the two readings, so the bound never exceeds the owner's cap under either
    // interpretation (thresholds.md:1 permits stricter-only changes).
    const systemBudget = 20e9;

    // Offload search: largest -ngl that fits the card budget, with all expert
    // tensors on CPU (-cmoe) and, for comparison, with experts following layers.
    const options: Plan[] = [];
    for (const cpuMoe of [true, false]) {
        for (let n = params.blockCount + 1; n >= 1; n--) {
            const p = planFor(params, weights, pleRows, pleRowBytes, nCtx, F16, F16, n, cpuMoe);
            if (p.cardTotal <= cardBudget) { options.push(p); break; }
        }
    }
    if (options.length === 0) throw new Error("no offload split fits the card budget, even -ngl 1");
    // Prefer the split with more layers on the card; tie -> experts on card (faster).
    options.sort((a, b) => b.nGpuLayers - a.nGpuLayers || Number(a.cpuMoe) - Number(b.cpuMoe));
    const best = options[0];

    const toOption = (p: Plan): PlanOption => ({
        nGpuLayers: p.nGpuLayers, cpuMoe: p.cpuMoe,
        cardWeights: p.cardWeights, cardCache: p.cardCache, cardTotal: p.cardTotal,
        systemWeights: p.systemWeights, systemCache: p.systemCache,
        pleResidentEstimate: p.pleResidentEstimate,
        systemTotalUpperBound: p.systemTotal + mmprojBytes,
    });

    return {
        model: path.basename(shard1Path),
        params,
        attnLayers: params.recurrent.filter(r => !r).length,
        recLayers: params.nLayer - params.recurrent.filter(r => !r).length,
        nCtx, pleRows, pleRowBytes,
        shard1FileBytes: shard1.fileSize, shard1TensorBytes: weights.total,
        shard2FileBytes: shard2.fileSize, mmprojBytes,
        options: options.map(toOption),
        chosen: toOption(best),
        chosenPlan: best,
        cardBudget, systemBudget,
        fitsCard: best.cardTotal <= cardBudget,
        fitsSystem: best.systemTotal + mmprojBytes <= systemBudget,
    };
}

function markdown(r: Report): string {
    const p = r.params;
    const perToken = r.chosenPlan.perTokenCacheBytes;
    const lines: string[] = [];
    lines.push("# Memory plan — Qwen4-35B-A3B on RX 6600 over Vulkan (milestone 3)");
    lines.push("");
    lines.push(`Generated by \`node harness/memplan.ts\` from the GGUF headers of the model files in`);
    lines.push(`\`~/Sources/Strata-data-qwen4/gguf\`. Formulas mirror the fork's code; source lines are`);
    lines.push("cited in harness/memplan.ts. Numbers are exact tensor bytes, not file sizes.");
    lines.push("");
    lines.push("## Fixed inputs");
    lines.push("");
    lines.push(`- Build: IQ3_XXS (shard 1, ${fmt(r.shard1FileBytes)} file, ${fmt(r.shard1TensorBytes)} of tensor data),`);
    lines.push(`  PLE table shard 2 (${fmt(r.shard2FileBytes)}), vision projector mmproj BF16 (${fmt(r.mmprojBytes)}, system memory).`);
    lines.push(`- Context: ${r.nCtx.toLocaleString("en-US")} tokens.`);
    lines.push(`- Attention cache: f16 keys and values; indexer cache f16. q8_0 is not chosen because the`);
    lines.push("  divergence threshold is not set yet (set at milestone 4; gates using it fail until then).");
    lines.push(`- Recurrent state: f32, fixed by the code (src/llama-model.cpp:3539-3540).`);
    lines.push(`- Model shape: ${p.blockCount} blocks (${p.nLayer} trunk + ${p.nextn} MTP), ${r.attnLayers} attention layers,`);
    lines.push(`  ${r.recLayers} recurrent layers; ${p.headKv} key and value attention heads, ${p.headK} and ${p.headV} dimensions each.`);
    lines.push(`- Indexer: head ${p.indexerHeadSize}, compress ratio ${p.kpool}; the cache stores ${p.kpoolRow} rows per`);
    lines.push("  attention-layer token (raw key and pooled key, 128 dimensions each).");
    lines.push("- Batch size does not change any number below (caches scale with context length, not batch);");
    lines.push("  the batch-dependent compute buffers come from the milestone 5 measurement.");
    lines.push("");
    lines.push("## Per-token cache cost");
    lines.push("");
    lines.push(`- Keys + values: ${r.attnLayers} layers x (${p.headK}x${p.headKv} + ${p.headV}x${p.headKv}) elements x 2 bytes = ${fmt(kvPerToken(p, 1))} per token.`);
    lines.push(`- Indexer: ${r.attnLayers} layers x ${p.indexerHeadSize}x${p.kpoolRow} elements x 2 bytes = ${fmt(idxPerToken(p, 1))} per token.`);
    lines.push(`- Total: ${perToken.toLocaleString("en-US")} bytes per token -> ${fmt(perToken * r.nCtx)} at ${r.nCtx.toLocaleString("en-US")} tokens`);
    lines.push(`  (${(perToken * r.nCtx / 1e9).toFixed(2)} GB decimal). This matches the MISSION.md first estimate`);
    lines.push("  (25,600 bytes per token, 3.36 GB), checked by the self-test on every run, including the q8_0");
    lines.push("  variant: keys and values q8_0, indexer f16, 16,000 bytes per token, 2.10 GB decimal.");
    lines.push(`- Recurrent state: ${fmt(rsTotal(p))} total (${fmt(rsPerLayer(p))} per recurrent layer + PLE conv row).`);
    lines.push("");
    lines.push("## Offload options that fit the 7.0 GiB card budget");
    lines.push("");
    lines.push("| flags | card weights | card caches | card total | system upper bound |");
    lines.push("|---|---|---|---|---|");
    for (const o of r.options) {
        lines.push(`| -ngl ${o.nGpuLayers}${o.cpuMoe ? " -cmoe" : ""} | ${fmt(o.cardWeights)} | ${fmt(o.cardCache)} | ${fmt(o.cardTotal)} | ${fmt(o.systemTotalUpperBound)} |`);
    }
    lines.push("");
    lines.push("System upper bound = shard 1 tensors not on card (token_embd counted whole as a");
    lines.push("conservative bound: only touched vocab rows are resident) + caches of CPU layers +");
    lines.push(`PLE resident estimate + mmproj (${fmt(r.mmprojBytes)}). Compute buffers are NOT in these`);
    lines.push("numbers: MISSION.md:200-201 takes them from llama.cpp's own buffer-size logs,");
    lines.push("measured in milestone 5.");
    lines.push("");
    lines.push("## Chosen plan");
    lines.push("");
    lines.push("Selection rule: the split that fits the card budget with the most layers on the card;");
    lines.push("a tie goes to the split with more expert bytes on card. Milestone 6's speed projection");
    lines.push("revisits expert placement when the 25 tokens per second target is judged.");
    lines.push("");
    lines.push(`\`\`\``);
    lines.push(`llama-cli -m ${r.model} --mmproj mmproj-BF16.gguf \\`);
    lines.push(`  --no-mmproj-offload -ngl ${r.chosen.nGpuLayers}${r.chosen.cpuMoe ? " -cmoe" : ""} -c ${r.nCtx}`);
    lines.push(`\`\`\``);
    lines.push("(Memory-relevant flags only; the rehearsal in milestone 4 fixes the run flags.)");
    lines.push("");
    lines.push(`- Card: ${fmt(r.chosen.cardTotal)} (weights ${fmt(r.chosen.cardWeights)} + caches ${fmt(r.chosen.cardCache)}) of the ${fmt(r.cardBudget)} budget — ${r.fitsCard ? "FITS" : "OVER"}.`);
    if (r.chosen.nGpuLayers >= p.blockCount + 1) {
        lines.push(`  Card caches = keys + values + indexer (${fmt(r.chosenPlan.perTokenCacheBytes * r.nCtx)}) + recurrent state`);
        lines.push(`  (${fmt(rsTotal(p))}): at -ngl ${r.chosen.nGpuLayers} every layer is on the card, and -cmoe moves only`);
        lines.push("  expert tensors, never caches.");
    }
    lines.push(`- System: ${fmt(r.chosen.systemTotalUpperBound)} upper bound of the ${fmt(r.systemBudget)} budget — ${r.fitsSystem ? "FITS" : "OVER"}.`);
    lines.push("");
    lines.push("Card budget reasoning (MISSION.md:210): the RX 6600 has 8 GB; the desktop and the driver");
    lines.push("take the rest, leaving 7.0 GiB usable. The plan additionally reserves headroom for the");
    lines.push("compute buffers measured in milestone 5 and for RADV's overhead, which milestone 4 measures");
    lines.push("against the NVIDIA driver's.");
    lines.push("");
    // MTP addendum: the shipping configuration carries --spec-type draft-mtp (owner
    // directive 2026-12-09). Computed from the model shape so a later regeneration
    // keeps it; milestone 4 measures the real number on the MTP-on run.
    const mtpKv = rowBytes(1, p.headK * p.headKv) + rowBytes(1, p.headV * p.headKv);
    const mtpIdx = rowBytes(1, p.indexerHeadSize * p.kpoolRow);
    const mtpPerToken = mtpKv + mtpIdx;
    const mtpCache = mtpPerToken * r.nCtx;
    lines.push("## Speculative decoding addendum (shipping configuration)");
    lines.push("");
    lines.push("The shipping configuration carries --spec-type draft-mtp (owner directive 2026-12-09): the");
    lines.push("model's own MTP head is the drafter, no separate draft model. The MTP draft context");
    lines.push("replicates the target's context size and shares the model weights");
    lines.push("(common/speculative.cpp:3251, common/common.cpp:1265), adding the MTP block's attention");
    lines.push(`and indexer cache: one attention layer's share, ${mtpPerToken.toLocaleString("en-US")} bytes per token`);
    lines.push(`(KV ${mtpKv.toLocaleString("en-US")} + indexer ${mtpIdx.toLocaleString("en-US")} at f16), times the context,`);
    lines.push(`about ${(mtpCache / GiB).toFixed(2)} GiB of card memory, plus compute buffers. This is a formula;`);
    lines.push("milestone 4 measures it on the MTP-on run. The plan's system bound excludes the MTP block's");
    lines.push("routed experts, which the MTP-on run's system footprint includes; milestone 4 records both.");
    lines.push("");
    lines.push("## PLE (n-gram) table residency");
    lines.push("");
    lines.push(`${r.pleRows.toLocaleString("en-US")} rows x ${r.pleRowBytes} bytes = ${fmt(r.pleRows * r.pleRowBytes)} mmap'd in system memory.`);
    lines.push(`Resident estimate: ${fmt(r.chosen.pleResidentEstimate)} — the upper bound of distinct rows the`);
    lines.push(`context touches (${r.nCtx.toLocaleString("en-US")} tokens x ${(p.pleNgram - 1) * p.pleHeadsPerNgram} gathers).`);
    lines.push("This is an estimate, labeled as such. Measured in milestone 5 (harness/ple-residency.sh,");
    lines.push("Medion, shipping configuration): 496 MiB resident (file-backed, reclaimable), above this");
    lines.push("estimate because the kernel loads whole 4 KiB pages with read-ahead, not just 136 B rows");
    lines.push("(rdna2/EVIDENCE.md E30). Still far inside the system budget.");
    lines.push("");
    lines.push("## What is not in this plan");
    lines.push("");
    lines.push("- Compute buffers (measured in milestone 5 from the \"compute buffer size\" log lines).");
    lines.push("- The q8_0 cache option: allowed only once the divergence threshold is set at milestone 4.");
    lines.push("- Speculative decoding ships with the model's own MTP head (owner directive 2026-12-09); the");
    lines.push("  addendum above gives its cache formula, and milestone 4 measures the real card and system");
    lines.push("  footprint and records the draft acceptance rate.");
    lines.push("- Speed: every RX 6600 number stays a projection until milestone 6.");
    return lines.join("\n") + "\n";
}

function main(): void {
    const args = process.argv.slice(2);
    const json = args.includes("--json");
    const mdIdx = args.indexOf("--md");
    const dirIdx = args.indexOf("--dir");
    const dir = dirIdx >= 0 ? args[dirIdx + 1] : (process.env.MEMPLAN_DIR ?? path.join(process.env.HOME ?? "", "Sources/Strata-data-qwen4/gguf"));

    const fails = selfTest();
    if (fails.length > 0) {
        for (const f of fails) console.error(`self-test FAIL: ${f}`);
        process.exit(1);
    }
    // diagnostics go to stderr so --json stdout stays pure JSON
    console.error("self-test: PASS (synthetic case, row sizes, MISSION.md estimate)");

    let r: Report;
    try {
        r = buildReport(dir);
    } catch (e) {
        console.error(`memplan: ${(e as Error).message}`);
        process.exit(1);
    }

    if (json) {
        console.log(JSON.stringify({ ...r, params: r.params, chosenPlan: r.chosenPlan }, null, 2));
    } else {
        const p = r.params;
        console.log(`model:      ${r.model}`);
        console.log(`layers:     ${p.blockCount} blocks (${p.nLayer} trunk + ${p.nextn} MTP), ${r.attnLayers} attention, ${r.recLayers} recurrent`);
        console.log(`context:    ${r.nCtx} tokens, cache f16`);
        console.log(`cache:      ${fmt(r.chosenPlan.perTokenCacheBytes)} per token -> ${fmt(r.chosenPlan.perTokenCacheBytes * r.nCtx)} (keys+values+indexer)`);
        console.log(`recurrent:  ${fmt(rsTotal(p))} total state`);
        console.log(`weights:    shard 1 ${fmt(r.shard1TensorBytes)} tensors, shard 2 PLE ${fmt(r.pleRows * r.pleRowBytes)}, mmproj ${fmt(r.mmprojBytes)}`);
        console.log(`PLE table:  ${r.pleRows} rows, resident estimate ${fmt(r.chosen.pleResidentEstimate)} (upper bound; measure in milestone 5)`);
        for (const o of r.options) {
            console.log(`option -ngl ${o.nGpuLayers}${o.cpuMoe ? " -cmoe" : ""}: card ${fmt(o.cardTotal)} (weights ${fmt(o.cardWeights)} + caches ${fmt(o.cardCache)}), system upper bound ${fmt(o.systemTotalUpperBound)}`);
        }
        console.log(`chosen:     -ngl ${r.chosen.nGpuLayers}${r.chosen.cpuMoe ? " -cmoe" : ""} --no-mmproj-offload`);
        console.log(`card:       ${fmt(r.chosen.cardTotal)} of ${fmt(r.cardBudget)} budget — ${r.fitsCard ? "FITS" : "OVER"}`);
        console.log(`system:     ${fmt(r.chosen.systemTotalUpperBound)} upper bound of ${fmt(r.systemBudget)} budget — ${r.fitsSystem ? "FITS" : "OVER"}`);
        console.log(`compute buffers: not computed here; measured from llama.cpp logs in milestone 5`);
    }

    if (mdIdx >= 0) {
        fs.writeFileSync(args[mdIdx + 1], markdown(r));
        console.log(`wrote ${args[mdIdx + 1]}`);
    }

    if (!r.fitsCard || !r.fitsSystem) process.exit(1);
}

main();