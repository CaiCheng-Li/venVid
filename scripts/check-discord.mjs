/*
 * Vencord, a Discord client mod
 * Copyright (c) 2026 Caicheng Li
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

// Checks that VenVid's lookups still match the code Discord is serving right now.
//
//     node scripts/check-discord.mjs [stable|ptb|canary] [--source <plugin folder>]
//
// Discord's scripts are downloaded and searched as text. They are never run, and no account is used.
// Exit codes: 0 = everything matches, 1 = a lookup is broken, 2 = could not tell.

import { appendFileSync, readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { parseArgs } from "node:util";
import vm from "node:vm";

const HOSTS = {
    stable: "https://discord.com",
    ptb: "https://ptb.discord.com",
    canary: "https://canary.discord.com"
};
const CONCURRENCY = 12;

class Inconclusive extends Error { }

const { values, positionals } = parseArgs({ allowPositionals: true, options: { source: { type: "string" } } });
const channel = positionals[0] ?? "stable";
const host = HOSTS[channel];
if (!host) {
    console.error(`Unknown channel "${channel}". Use one of: ${Object.keys(HOSTS).join(", ")}`);
    process.exit(2);
}
const pluginDir = values.source ?? join(dirname(fileURLToPath(import.meta.url)), "..");

// Read the patterns out of the plugin, so this cannot drift from what ships.
function literal(file, pattern, label) {
    const found = readFileSync(join(pluginDir, file), "utf8").match(pattern);
    if (!found) throw new Inconclusive(`Could not read the ${label} from ${file}. Update check-discord.mjs alongside it.`);
    return new Function(`return ${found[1]}`)();
}

// Vencord's \i extension, as in tests/matchers.test.ts.
const expand = source => source.replaceAll(/(\\*)\\i/g, (match, escapes) =>
    escapes.length % 2 === 0 ? `${escapes}(?:[A-Za-z_$][\\w$]*)` : match.slice(1));

async function download(url) {
    for (let attempt = 1; ; attempt++) {
        try {
            const res = await fetch(url, { signal: AbortSignal.timeout(60_000) });
            if (!res.ok) throw new Error(`HTTP ${res.status}`);
            return await res.text();
        } catch (error) {
            if (attempt === 3) throw new Inconclusive(`Could not download ${url}: ${error.message}`);
            await new Promise(resolve => setTimeout(resolve, attempt * 2000));
        }
    }
}

/** Filenames of the chunks Discord only loads on demand, read from webpack's chunk filename function. */
function lazyChunks(script) {
    const end = script.search(/\[\w+\]\+"\.js"/);
    const start = end === -1 ? -1 : script.lastIndexOf(".u=", end);
    if (start === -1) return [];

    const body = script.slice(start, end);
    const mapStart = body.lastIndexOf("({");
    const prefixed = body.slice(0, mapStart).endsWith('"."+');
    return [
        ...Array.from(body.slice(0, mapStart).matchAll(/(\w+)===\w+\)return""\+\w+\+"(\.[0-9a-f]+\.js)"/g), m => Number(m[1]) + m[2]),
        ...Array.from(body.slice(mapStart).matchAll(/(\w+):"([0-9a-f]{16,})"/g), m => `${prefixed ? Number(m[1]) + "." : ""}${m[2]}.js`)
    ];
}

const uploadFind = literal("patches.ts", /find:\s*("[^"\n]*")/, "upload find string");
const uploadMatch = expand(literal("patches.ts", /match:\s*(\/.+\/),?\r?\n/, "upload match").source);
const uploadReplace = literal("patches.ts", /replace:\s*("[^"\n]*")/, "upload replacement").replaceAll("$self", "plugin");
const floorMatch = expand(literal("limits.ts", /findByCodeLazy\(\s*(\/.+\/)\s*\)/, "upload floor finder").source).replace(/^\^/, "").replace(/\$$/, "");

const checks = {
    upload: { label: "Upload hook", file: "patches.ts", ok: false, detail: "Discord's upload function was not found at all." },
    limit: { label: "Upload limit lookup", file: "limits.ts", ok: false, detail: "No function reads both the user's and the server's limit." },
    floor: { label: "Minimum upload limit lookup", file: "limits.ts", ok: false, detail: "No function matches the pattern." }
};

function inspect(name, text) {
    if (text.includes(uploadFind)) {
        const count = [...text.matchAll(new RegExp(uploadMatch, "g"))].length;
        checks.upload.detail = `Found the upload code in ${name}, but the pattern matches ${count} times instead of once.`;
        if (count === 1) {
            try {
                // Compiles the patched script without running it.
                new vm.Script(text.replace(new RegExp(uploadMatch), uploadReplace));
                checks.upload.ok = true;
                checks.upload.detail = `Matches once in ${name}.`;
            } catch (error) {
                checks.upload.detail = `The patched code in ${name} is not valid JavaScript: ${error.message}`;
            }
        }
    }
    if (!checks.limit.ok && /\.getUserMaxFileSize\([^]{0,400}?\.getGuild\(/.test(text)) {
        checks.limit.ok = true;
        checks.limit.detail = `Found in ${name}.`;
    }
    const floors = [...text.matchAll(new RegExp(floorMatch, "g"))];
    if (floors.length) {
        const ok = floors.length === 1 && (checks.floor.ok || !checks.floor.seen);
        checks.floor.seen = true;
        checks.floor.ok = ok;
        checks.floor.detail = ok ? `Found in ${name}: \`${floors[0][0]}\`` : "More than one function matches, so the wrong one could be picked.";
    }
}

async function run() {
    const html = await download(`${host}/app`);
    const build = html.match(/"BUILD_NUMBER":\s*"(\d+)"/)?.[1] ?? "unknown";
    console.log(`Discord ${channel}, build ${build}`);

    const seen = new Set();
    const lazy = new Set();
    // Stops early once everything is found, to keep the number of requests down.
    const scan = async names => {
        const queue = names.filter(name => !seen.has(name));
        await Promise.all(Array.from({ length: CONCURRENCY }, async () => {
            while (queue.length && !Object.values(checks).every(check => check.ok)) {
                const name = queue.shift();
                seen.add(name);
                const text = await download(`${host}/assets/${name}`);
                inspect(name, text);
                for (const chunk of lazyChunks(text)) lazy.add(chunk);
            }
        }));
    };

    const initial = [...new Set(Array.from(html.matchAll(/\/assets\/([\w.-]+\.js)/g), m => m[1]))];
    if (!initial.length) throw new Inconclusive("Discord's page lists no scripts.");
    await scan(initial);
    if (!Object.values(checks).every(check => check.ok)) {
        // Without the full list, "not found" would prove nothing.
        if (lazy.size < 500) throw new Inconclusive(`Only found ${lazy.size} on-demand scripts. Discord probably changed how it names them.`);
        await scan([...lazy]);
    }
    console.log(`Searched ${seen.size} scripts`);
    return build;
}

let build = "unknown";
let result;
let note = "";
try {
    build = await run();
    result = Object.values(checks).every(check => check.ok) ? "ok" : "broken";
} catch (error) {
    if (!(error instanceof Inconclusive)) throw error;
    result = "inconclusive";
    note = error.message;
}

const report = [
    `Discord ${channel}, build ${build}: **${{ ok: "all lookups match", broken: "VenVid is broken", inconclusive: "could not tell" }[result]}**`,
    "",
    ...(note ? [note] : [
        "| Lookup | File | Result | Details |",
        "| --- | --- | --- | --- |",
        ...Object.values(checks).map(check => `| ${check.label} | \`${check.file}\` | ${check.ok ? "OK" : "Broken"} | ${check.detail.replaceAll("|", "\\|")} |`)
    ]),
    ""
].join("\n");
console.log(`\n${report}`);
if (process.env.REPORT_FILE) appendFileSync(process.env.REPORT_FILE, report);
if (process.env.GITHUB_STEP_SUMMARY) appendFileSync(process.env.GITHUB_STEP_SUMMARY, report);
if (process.env.GITHUB_OUTPUT) appendFileSync(process.env.GITHUB_OUTPUT, `result=${result}\n`);
process.exitCode = { ok: 0, broken: 1, inconclusive: 2 }[result];
