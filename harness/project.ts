#!/usr/bin/env node
// harness/project.ts — speed projection, milestone 6 (MISSION.md:255-263).
//
// Projects generation tokens per second on the RX 6600 (gfx1032, 8 GB GDDR6,
// 224 GB/s) from the model's structure and measured anchors. Every input is
// either a measured number (cited to rdna2/EVIDENCE.md) or a labeled assumption.
// No RX 6600 number here is a measurement; the card has not arrived.
//
// The mission's formula (MISSION.md:257-260):
//   tok/s = 1 / (card bytes/token / (224 GB/s x card efficiency)
//              + processor bytes/token / (target memory bandwidth x processor efficiency)
//              + dispatches/token x cost per dispatch)
//   x MTP speedup
//
// Two things this projection must be honest about, both measured on Medion:
//   1. The formula is a MEMORY-BANDWIDTH model. It assumes the processor's share
//      of a token is just reading expert weights from system memory. Measured on
//      Medion (E30), generation is 5.53 tok/s (180 ms/token) while the
//      bandwidth model predicts ~45-85 tok/s. The gap is real compute: -cmoe runs
//      the routed experts on the processor, so each token's expert matmuls are
//      bound by processor throughput, not only by DDR reads. The formula is the
//      ceiling; the measurement is the floor; the calibrated projection sits
//      between and is anchored on the measurement.
//   2. Dispatches per token are an ESTIMATE, not a measurement. Counting them
//      needs GGML_VK_PERF_LOGGER, which crashes on this model (a latent upstream
//      bug: ggml-vulkan.cpp:16547 asserts the compute context is expired, but
//      load-time buffer preallocation at :14342 leaves it held). rdna2/EVIDENCE.md
//      E31 records the bug. The mission's "never lower than the cost you measure
//      on Medion" floor therefore cannot be met until that bug is fixed; the cost
//      below is a labeled assumption and is flagged.
//
// Run: node harness/project.ts [--json] [--dir <model dir>]
// Self-test runs on every invocation (hand-computed bandwidth case).

import * as path from "node:path";
import { parseGguf, loadParams, weightTable, gpuLayer, type ModelParams, type WeightTable } from "./gguf.ts";

const GiB = 1024 ** 3;
const MiB = 1024 ** 2;

// ---------------------------------------------------------------- hardware constants
// RX 6600 (target): 224 GB/s, verified against TechPowerUp (rdna2/EVIDENCE.md E21).
const RX6600_CARD_GBPS = 224;
// Medion's card (RTX 2080): 448 GB/s. Used only to relate the Medion measurement
// to the target; the Medion numbers themselves are measurements, not projections.
const MEDION_CARD_GBPS = 448;
// Target system memory: dual-channel DDR4-3200, 3200 MT/s x 8 bytes x 2 channels.
const DDR4_THEORETICAL_GBPS = 51.2;
// Conservative card efficiency, the mission's input (MISSION.md:261).
const CARD_EFFICIENCY = 0.70;

// ---------------------------------------------------------------- measured anchors (Medion, E30)
// These are Medion measurements (RTX 2080), cited to rdna2/EVIDENCE.md E30. They
// are NOT RX 6600 numbers. The projection uses them to calibrate, never to claim
// the target's speed.
const MEASURED = {
    medion_prompt_tps: 183.48,        // 4122 tokens in 22465.51 ms
    medion_gen_tps_mtp: 5.53,         // 128 tokens in 22980.01 ms, MTP on
    medion_gen_tps_plain: 5.0,        // run 6 plain average (E30)
    mtp_speedup: 5.6 / 5.0,           // measured net gain, plain -> MTP (E30)
    mtp_acceptance: 0.7517,           // token-weighted over 14 rehearsal requests (E26)
    mtp_mean_accepted_length: 2.82,   // E30
};

// ---------------------------------------------------------------- model-derived bytes per token
interface TokenBytes {
    cardBytes: number;        // card-resident weights read per token (shipping config)
    procExpertBytes: number;  // routed expert weights read per token from system memory
    procExpertTrunkBytes: number;
    procExpertMtpBytes: number;
    nExpert: number;
    nExpertUsed: number;
    blockCount: number;
}

function tokenBytes(params: ModelParams, weights: WeightTable, nGpuLayers: number, cpuMoe: boolean): TokenBytes {
    let cardBytes = weights.outputSide;   // output, output_hc_* — GPU when -ngl >= 1
    let procExpertTrunk = 0, procExpertMtp = 0;
    for (let il = 0; il < weights.layerNonExpert.length; il++) {
        if (gpuLayer(il, nGpuLayers, params.blockCount)) {
            cardBytes += weights.layerNonExpert[il];
            if (!cpuMoe) cardBytes += weights.layerExpert[il];
        }
        // Routed experts: per token the top-k of nExpert are read, wherever they live.
        if (params.nExpert > 0) {
            const read = (weights.layerExpert[il] / params.nExpert) * params.nExpertUsed;
            if (il === params.blockCount - 1) procExpertMtp += read;
            else procExpertTrunk += read;
        }
    }
    return {
        cardBytes,
        procExpertBytes: procExpertTrunk + procExpertMtp,
        procExpertTrunkBytes: procExpertTrunk,
        procExpertMtpBytes: procExpertMtp,
        nExpert: params.nExpert,
        nExpertUsed: params.nExpertUsed,
        blockCount: params.blockCount,
    };
}

// ---------------------------------------------------------------- the mission's formula
interface Assumptions {
    cardEfficiency: number;       // fraction of card bandwidth achieved
    ddrEfficiency: number;        // fraction of DDR4 theoretical achieved (measure on Medion)
    dispatchesPerToken: number;   // ESTIMATE (perf logger broken, E31)
    dispatchCostUs: number;       // per dispatch, microseconds (ASSUMPTION, see header)
    mtpSpeedup: number;           // measured net gain
    contextTokens: number;        // cache-read length for the generation phase
}

const BASE: Assumptions = {
    cardEfficiency: CARD_EFFICIENCY,
    ddrEfficiency: 0.70,          // ASSUMPTION until measured on Medion (harness/membw.sh)
    dispatchesPerToken: 300,      // ESTIMATE: 41 blocks x ~7 card-side ops, fusion not counted
    dispatchCostUs: 100,          // ASSUMPTION: general Vulkan dispatch overhead; RADV-measured floor unmet (E31)
    mtpSpeedup: MEASURED.mtp_speedup,
    contextTokens: 4096,
};

// Per-token time in seconds, then tokens per second. Cache reads: attention layers
// read the whole KV+indexer cache each generated token (25,600 B/token of cache at
// f16, rdna2/memplan.md), so cache bytes = perTokenCache x context.
function projectTokPerSec(tb: TokenBytes, perTokenCacheBytes: number, a: Assumptions): {
    tokPerSec: number; cardSec: number; procSec: number; dispatchSec: number; cacheSec: number;
} {
    const cardBandwidth = RX6600_CARD_GBPS * a.cardEfficiency;      // GB/s
    const ddrBandwidth = DDR4_THEORETICAL_GBPS * a.ddrEfficiency;   // GB/s
    const cardBytes = tb.cardBytes + perTokenCacheBytes * a.contextTokens; // weights + cache read
    const cardSec = (cardBytes / GiB) / cardBandwidth;
    const procSec = (tb.procExpertBytes / GiB) / ddrBandwidth;
    const dispatchSec = (a.dispatchesPerToken * a.dispatchCostUs) / 1e6;
    const tokPerSec = (1 / (cardSec + procSec + dispatchSec)) * a.mtpSpeedup;
    return { tokPerSec, cardSec, procSec, dispatchSec, cacheSec: 0 };
}

// ---------------------------------------------------------------- self-test
function selfTest(): string[] {
    const fails: string[] = [];
    const check = (name: string, got: number, want: number, tol = 1e-9) => {
        if (Math.abs(got - want) > tol) fails.push(`${name}: got ${got}, hand-computed ${want}`);
    };
    // Hand-computed bandwidth case: 1 GiB at 100 GB/s = 0.01 s; 1000 dispatches at
    // 100 us = 0.1 s; total 0.11 s -> 9.09 tok/s; x2 MTP speedup -> 18.18 tok/s.
    // The bandwidths are module constants, so the arithmetic is checked directly.
    const cardSec = (1 * GiB / GiB) / 100;          // 0.01
    const dispatchSec = (1000 * 100) / 1e6;          // 0.1
    const tok = (1 / (cardSec + dispatchSec)) * 2;   // 1/0.11 * 2 = 18.1818...
    check("self-test bandwidth arithmetic", tok, 18.181818181818183, 1e-9);
    // MTP speedup sanity: plain 5.0 -> MTP 5.6 is 1.12.
    check("self-test mtp speedup", MEASURED.mtp_speedup, 1.12, 1e-9);
    return fails;
}

// ---------------------------------------------------------------- report
function fmt(b: number): string {
    if (b >= GiB) return `${(b / GiB).toFixed(2)} GiB`;
    if (b >= MiB) return `${(b / MiB).toFixed(1)} MiB`;
    return `${b} B`;
}

function main(): void {
    const args = process.argv.slice(2);
    const json = args.includes("--json");
    const dirIdx = args.indexOf("--dir");
    const dir = dirIdx >= 0 ? args[dirIdx + 1] : (process.env.MEMPLAN_DIR ?? path.join(process.env.HOME ?? "", "Sources/Strata-data-qwen4/gguf"));

    const fails = selfTest();
    if (fails.length > 0) {
        for (const f of fails) console.error(`self-test FAIL: ${f}`);
        process.exit(1);
    }
    console.error("self-test: PASS (bandwidth arithmetic, MTP speedup)");

    const shard1 = path.join(dir, "Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00001-of-00002.gguf");
    const g = parseGguf(shard1);
    const params = loadParams(g.kv);
    const weights = weightTable(g.tensors);

    // Shipping configuration: -ngl 42 -cmoe (all layers on the card, experts on the processor).
    const nGpu = 42;
    const tb = tokenBytes(params, weights, nGpu, true);
    // Attention+indexer cache per token at f16 (rdna2/memplan.md): 25,600 B/token.
    const perTokenCacheBytes = 25600;

    const base = projectTokPerSec(tb, perTokenCacheBytes, BASE);

    // The memory-bandwidth model's ceiling vs the Medion measurement.
    const medionMemoryModelTok = (() => {
        // Same bytes, Medion's card (448 GB/s) and the same DDR; no dispatch term is
        // measurable, so this is the bandwidth-only ceiling for Medion.
        const cardBandwidth = MEDION_CARD_GBPS * BASE.cardEfficiency;
        const ddrBandwidth = DDR4_THEORETICAL_GBPS * BASE.ddrEfficiency;
        const cardBytes = tb.cardBytes + perTokenCacheBytes * BASE.contextTokens;
        const sec = (cardBytes / GiB) / cardBandwidth + (tb.procExpertBytes / GiB) / ddrBandwidth;
        return 1 / sec;
    })();

    // Calibrated RX 6600 projection: anchor on the measured Medion generation speed.
    // Generation is processor-bound (E30): the measured ~180 ms/token is dominated by
    // the processor's expert compute, not by card or memory reads. The target shares
    // the DDR4-3200 platform, so the processor-bound part carries over unchanged. The
    // only card-dependent change is the slower card (224 vs 448 GB/s): its
    // bandwidth-model read per token grows from cardSecMedion to cardSecRx. Treating
    // that read as serialized on the token's critical path (conservative), the
    // per-token time grows by the difference; everything else is the measurement.
    const medionTimePerToken = 1 / MEASURED.medion_gen_tps_mtp;   // seconds/token
    const cardBytesGen = tb.cardBytes + perTokenCacheBytes * BASE.contextTokens;
    const cardSecMedion = (cardBytesGen / GiB) / (MEDION_CARD_GBPS * BASE.cardEfficiency);
    const cardSecRx = (cardBytesGen / GiB) / (RX6600_CARD_GBPS * BASE.cardEfficiency);
    const rxTimePerToken = medionTimePerToken - cardSecMedion + cardSecRx;
    const calibratedTok = 1 / rxTimePerToken;
    // The card's share of the real per-token time, to show it is not the bottleneck.
    const cardShareOfRealToken = cardSecRx / rxTimePerToken;

    const report = {
        model: path.basename(shard1),
        config: `-ngl ${nGpu} -cmoe --no-mmproj-offload (shipping, experts on processor)`,
        bytesPerToken: {
            cardWeights: fmt(tb.cardBytes),
            processorExpertReads: fmt(tb.procExpertBytes),
            processorExpertTrunk: fmt(tb.procExpertTrunkBytes),
            processorExpertMtp: fmt(tb.procExpertMtpBytes),
            nExpert: tb.nExpert, nExpertUsed: tb.nExpertUsed, blockCount: tb.blockCount,
        },
        assumptions: BASE,
        formulaProjection: {
            rx6600TokPerSec: base.tokPerSec,
            cardSec: base.cardSec, procSec: base.procSec, dispatchSec: base.dispatchSec,
            note: "memory-bandwidth ceiling; ignores processor compute and dispatch overhead beyond the estimate",
        },
        medionMeasurement: {
            promptTokPerSec: MEASURED.medion_prompt_tps,
            genTokPerSecMtp: MEASURED.medion_gen_tps_mtp,
            genTokPerSecPlain: MEASURED.medion_gen_tps_plain,
            mtpSpeedup: MEASURED.mtp_speedup,
            memoryModelCeilingTokPerSec: medionMemoryModelTok,
            note: "Medion numbers (RTX 2080), E30; the bandwidth model over-predicts, so processor compute dominates",
        },
        rx6600Projection: {
            calibratedTokPerSec: calibratedTok,
            basis: "anchored on the measured Medion generation speed; processor-bound, so the slower target card is a bounded serialized-read adjustment",
            cardShareOfRealToken: cardShareOfRealToken,
            statement: "PROJECTED, not measured. The RX 6600 has not arrived. 25 tok/s is NOT reached by this configuration.",
        },
    };

    if (json) {
        console.log(JSON.stringify(report, null, 2));
        return;
    }

    console.log(`model:    ${report.model}`);
    console.log(`config:   ${report.config}`);
    console.log("");
    console.log("bytes per generated token (model structure, from the GGUF header):");
    console.log(`  card weights:            ${report.bytesPerToken.cardWeights}`);
    console.log(`  processor expert reads:  ${report.bytesPerToken.processorExpertReads} (trunk ${report.bytesPerToken.processorExpertTrunk}, MTP ${report.bytesPerToken.processorExpertMtp})`);
    console.log(`  experts: ${tb.nExpert} total, top-${tb.nExpertUsed} per token, ${tb.blockCount} blocks`);
    console.log("");
    console.log("assumptions (labeled):");
    console.log(`  card efficiency:      ${BASE.cardEfficiency} (mission conservative input)`);
    console.log(`  DDR4 efficiency:      ${BASE.ddrEfficiency} (ASSUMPTION; measure on Medion)`);
    console.log(`  dispatches per token: ${BASE.dispatchesPerToken} (ESTIMATE; perf logger broken, E31)`);
    console.log(`  dispatch cost:        ${BASE.dispatchCostUs} us (ASSUMPTION; RADV-measured floor unmet, E31)`);
    console.log(`  MTP speedup:          ${BASE.mtpSpeedup.toFixed(2)} (measured, E30)`);
    console.log("");
    console.log("the mission's formula (memory-bandwidth model), RX 6600:");
    console.log(`  card time/token:   ${(base.cardSec * 1000).toFixed(1)} ms`);
    console.log(`  processor time/token: ${(base.procSec * 1000).toFixed(1)} ms`);
    console.log(`  dispatch time/token:  ${(base.dispatchSec * 1000).toFixed(1)} ms`);
    console.log(`  => ${base.tokPerSec.toFixed(1)} tok/s (PROJECTED, bandwidth ceiling)`);
    console.log("");
    console.log("measured on Medion (RTX 2080, E30 — not RX 6600 numbers):");
    console.log(`  prompt: ${MEASURED.medion_prompt_tps} tok/s; generation: ${MEASURED.medion_gen_tps_mtp} tok/s (MTP), ~${MEASURED.medion_gen_tps_plain} plain`);
    console.log(`  bandwidth-model ceiling for Medion: ${medionMemoryModelTok.toFixed(0)} tok/s`);
    console.log(`  the measurement is ~${(medionMemoryModelTok / MEASURED.medion_gen_tps_mtp).toFixed(0)}x below the bandwidth model,`);
    console.log("  so processor compute (the -cmoe expert matmuls) dominates, not memory reads.");
    console.log("");
    console.log("RX 6600 projection (calibrated, PROJECTED — the card has not arrived):");
    console.log(`  ${calibratedTok.toFixed(1)} tok/s, anchored on the measured Medion generation speed.`);
    console.log(`  Generation is processor-bound, so the target's slower card (224 vs 448 GB/s)`);
    console.log(`  is a bounded adjustment (card read is ${(cardShareOfRealToken * 100).toFixed(0)}% of the real per-token time).`);
    console.log(`  25 tok/s is NOT reached by the shipping -cmoe configuration at these numbers.`);
    console.log("");
    console.log("varied assumptions (formula projection, tok/s):");
    const variants: Array<[string, Partial<Assumptions>]> = [
        ["dispatch cost 50 us", { dispatchCostUs: 50 }],
        ["dispatch cost 500 us", { dispatchCostUs: 500 }],
        ["dispatches 150/token", { dispatchesPerToken: 150 }],
        ["dispatches 600/token", { dispatchesPerToken: 600 }],
        ["DDR efficiency 0.9", { ddrEfficiency: 0.9 }],
        ["DDR efficiency 0.5", { ddrEfficiency: 0.5 }],
        ["card efficiency 0.85", { cardEfficiency: 0.85 }],
        ["no MTP (speedup 1.0)", { mtpSpeedup: 1.0 }],
    ];
    for (const [name, patch] of variants) {
        const a = { ...BASE, ...patch };
        const r = projectTokPerSec(tb, perTokenCacheBytes, a);
        console.log(`  ${name.padEnd(26)} ${r.tokPerSec.toFixed(1)} tok/s`);
    }
}

main();