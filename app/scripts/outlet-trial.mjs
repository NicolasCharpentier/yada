#!/usr/bin/env node
// End-to-end trial of the outlet: real app, real models, a WAV file in place of the microphone.
// Nothing is listened to or pasted.   node scripts/outlet-trial.mjs [WAV]   (after `blood build -o build/yada`)
// Message types and fields are French: they are the protocol (see OUTLET.md).
import { spawn } from "node:child_process";
import { mkdtempSync, readFileSync, statSync, existsSync, readdirSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import assert from "node:assert/strict";

const app = resolve(import.meta.dirname, "..");
const folder = mkdtempSync(join(tmpdir(), "yada-outlet-"));
const wav = process.argv[2] ? resolve(process.argv[2]) : padded(join(app, "tests/audio/two-sentences-stop.wav"));
// The clip plus three seconds of silence: silence is what ends an outlet dictation.
function padded(clip) {
  const b = Buffer.concat([readFileSync(clip), Buffer.alloc(3 * 32000)]), data = b.indexOf("data", 12);
  b.writeUInt32LE(b.length - 8, 4);
  b.writeUInt32LE(b.length - data - 8, data + 4);
  const file = join(folder, "clip.wav");
  writeFileSync(file, b);
  return file;
}
const PORT = 9333;
const yada = spawn(join(app, "build/yada"), ["--wav", wav, "--outlet", `${PORT}`, "--shortcut", "cmd+ctrl+alt+shift+b"], { cwd: app, env: { ...process.env, TMPDIR: folder } });
let log = "";
yada.stderr.on("data", (d) => (log += d));
process.on("exit", () => { yada.kill(); rmSync(folder, { recursive: true, force: true }); });
const audio = join(folder, "audio-prise");
const files = () => existsSync(audio) ? readdirSync(audio).filter(n => n.endsWith(".wav")) : [];
setTimeout(() => { console.error(log, "\nover a minute: giving up"); process.exit(1); }, 60000).unref();
const sleep = (ms) => new Promise((f) => setTimeout(f, ms));
async function waitFor(what, ms, name) {
  for (const end = Date.now() + ms; Date.now() < end; await sleep(5)) { const r = what(); if (r) return r; }
  console.error(log);
  throw new Error(`too long: ${name}`);
}

await waitFor(() => log.includes("outlet: open"), 30000, "opening");
const file = join(folder, "yada-prise.json");
const { url, jeton } = JSON.parse(readFileSync(file, "utf8"));
assert.equal(statSync(file).mode & 0o777, 0o600);

// The fields of each message and their exact type (OUTLET.md): a strict client refuses 1 for true.
const boolean = (v) => typeof v === "boolean", string = (v) => typeof v === "string";
const CONTRACT = {
  ecoute: { pret: boolean },
  niveau: { v: (v) => typeof v === "number" && v >= 0 && v <= 1 },
  parole: {},
  texte: { stable: string, provisoire: string },
  finalisation: {},
  final: { texte: string, duree_s: (v) => typeof v === "number" && v >= 0 },
  annule: {},
  erreur: { code: (v) => ["jeton", "occupe", "demande", "moteur"].includes(v), message: string, fin: boolean },
};
const seenTypes = new Set();
function check(raw) {
  const { type, ...fields } = JSON.parse(raw), expected = CONTRACT[type];
  assert(expected, `message off contract: ${raw}`);
  assert.deepEqual(Object.keys(fields).sort(), Object.keys(expected).sort(), `fields off contract: ${raw}`);
  for (const [name, valid] of Object.entries(expected)) assert(valid(fields[name]), `"${name}" off contract: ${raw}`);
  seenTypes.add(type);
  return { type, ...fields };
}

async function client() {
  const ws = new WebSocket(url);
  const c = { ws, received: [], closed: false, say: (m) => ws.send(JSON.stringify(m)) };
  ws.onmessage = ({ data }) => c.received.push({ t: performance.now(), ...check(data) });
  ws.onclose = () => (c.closed = true);
  await new Promise((f, r) => { ws.onopen = f; ws.onerror = r; });
  c.failed = async (code, end) => { const e = await c.one("erreur"); assert.deepEqual([e.code, e.fin], [code, end]); };
  c.one = (type, ms = 25000) => waitFor(() => c.received.find((m) => m.type === type), ms, type);
  return c;
}
async function dictate(c, options = {}) {
  c.received = [];
  const t = performance.now();
  c.say({ type: "demarrer", jeton, ...options });
  const final = await c.one("final");
  const a = (type) => Math.round(c.received.find((m) => m.type === type)?.t - t);
  const frozen = c.received.findLast((m) => m.type === "finalisation").t;
  const texts = c.received.filter((m) => m.type === "texte");
  console.log(`  listening ${a("ecoute")} ms · voice ${a("parole")} ms · text ${a("texte")} ms · ${texts.length} texts · final ${Math.round(final.t - frozen)} ms after the end\n  "${final.texte}"`);
  return { texts, final };
}

const intruder = await client();
intruder.say({ type: "demarrer", jeton: "faux" });
await intruder.failed("jeton", true);
await waitFor(() => intruder.closed, 2000, "closing the intruder");
console.log("OK token");

const c = await client();
for (const name of ["cold", "warm"]) {
  console.log(name);
  const { texts, final } = await dictate(c);
  assert(final.texte.length > 10);
  assert(texts.length > 3);
  assert(texts.some((m) => m.provisoire));
}
assert.deepEqual(files(), []);
console.log("OK dictations ended by silence, no recording by default");

c.received = [];
c.say({ type: "demarrer", enregistrer: true });
await c.one("ecoute");
const d = await client();
d.say({ type: "demarrer", jeton });
await d.failed("occupe", true);
c.say({ type: "demarrer" });
await c.failed("occupe", false);
console.log("OK busy");
c.say({ type: "annuler" });
await c.one("annule", 2000);
const n = c.received.length;
await sleep(500);
assert.equal(c.received.length, n);
console.log("OK cancellation");

d.received = [];
d.say({ type: "demarrer", enregistrer: true });
await d.one("texte");
d.ws.close();
await sleep(300);
c.received = [];
assert.deepEqual(files(), []);
c.say({ type: "demarrer", enregistrer: true, fin_silence_ms: 0, attente_ms: 0 });
await c.one("texte");
c.say({ type: "arreter" });
await c.one("final", 5000);
console.log("OK a client leaves, then a requested stop");
const name = await waitFor(() => files()[0], 2000, "WAV");
assert.equal(statSync(audio).mode & 0o777, 0o700);
assert.equal(statSync(join(audio, name)).mode & 0o777, 0o600);
const copy = readFileSync(join(audio, name)), original = readFileSync(wav);
assert.equal(copy.toString("ascii", 0, 4), "RIFF");
assert.equal(copy.toString("ascii", 8, 16), "WAVEfmt ");
assert.equal(copy.readUInt16LE(20), 1);
assert.equal(copy.readUInt16LE(22), 1);
assert.equal(copy.readUInt32LE(24), 16000);
assert.equal(copy.readUInt16LE(34), 16);
assert.equal(copy.readUInt32LE(40), copy.length - 44);
assert(copy.length > 3244);
let offset = 12;
while (offset + 8 < original.length && original.toString("ascii", offset, offset + 4) !== "data")
  offset += 8 + original.readUInt32LE(offset + 4);
assert(copy.subarray(44).equals(original.subarray(offset + 8, offset + 8 + copy.length - 44)));
console.log("OK WAV private and identical to the signal sent");

c.received = [];
c.say({ type: "demarrer", enregistrer: 1 });
await c.failed("demande", true);

c.received = [];
c.say({ type: "demarrer", fin_silence_ms: "x" });
await c.failed("demande", true);
c.ws.send("anything");
await waitFor(() => c.received.filter((m) => m.type === "erreur").length === 2, 2000, "unknown message");
assert.equal(c.received.at(-1).fin, false);
console.log("OK invalid messages");

c.received = [];
c.say({ type: "demarrer", simuler: 3 });
await c.failed("demande", true);
c.received = [];
c.say({ type: "demarrer", simuler_erreur: "fire" });
await c.failed("demande", true);
for (const code of ["occupe", "moteur"]) {
  c.received = [];
  c.say({ type: "demarrer", simuler_erreur: code });
  await c.failed(code, true);
}
console.log("OK refused or failing simulations");

// A real dictation holds the engine: the simulation does not need it and does not disturb it.
const PHRASE = "Mets le dernier épisode de Fargo, puis baisse un peu le son. 🎬";
c.received = [];
c.say({ type: "demarrer" });
const e = await client();
e.say({ type: "demarrer", jeton, simuler: PHRASE, enregistrer: true });
const played = await e.one("final");
assert.equal(played.texte, PHRASE);
const kinds = e.received.map((m) => m.type).filter((g, i, all) => g !== "niveau" && all.indexOf(g) === i);
assert.deepEqual(kinds, ["ecoute", "parole", "texte", "finalisation", "final"]);
assert.equal(e.received[0].pret, true);
const seen = e.received.filter((m) => m.type === "texte");
assert(seen.some((m) => m.stable && m.provisoire.startsWith(" ")));
const levels = e.received.filter((m) => m.type === "niveau").length;
console.log(`OK simulation during a real dictation: ${seen.length} texts, ${levels} levels, ${Math.round(played.t - e.received[0].t)} ms`);
assert((await c.one("final")).texte.length > 10);

e.received = [];
e.say({ type: "demarrer", simuler: PHRASE });
await waitFor(() => e.received.filter((m) => m.type === "texte").length >= 3, 5000, "three words");
e.say({ type: "arreter" });
assert(PHRASE.startsWith((await e.one("final", 2000)).texte));
e.received = [];
e.say({ type: "demarrer", simuler: "", attente_ms: 500 });
assert.equal((await e.one("final", 3000)).texte, "");
e.received = [];
e.say({ type: "demarrer", simuler: PHRASE });
await e.one("texte");
e.say({ type: "annuler" });
await e.one("annule", 2000);
const before = e.received.length;
await sleep(500);
assert.equal(e.received.length, before);
console.log("OK simulation stopped, silent, cancelled");
assert.deepEqual([...seenTypes].sort(), Object.keys(CONTRACT).sort());
console.log("OK contract: fields and types of every message");
assert.deepEqual(files(), [name]);
// 29 older recordings and another file: only the oldest of the 30 WAV files must go.
for (let i = 0; i < 29; i++) writeFileSync(join(audio, "Prise-2020-01-01 10.00.00." + String(i).padStart(3, "0") + ".wav"), "");
writeFileSync(join(audio, "keepsake.wav"), "");
c.received = [];
c.say({ type: "demarrer", enregistrer: true });
await c.one("ecoute");
c.say({ type: "arreter" });
await c.one("final");
await waitFor(() => !files().includes("Prise-2020-01-01 10.00.00.000.wav"), 2000, "rotation");
assert.equal(files().length, 31);
assert(files().includes("keepsake.wav") && files().includes(name));
console.log("OK last 30 recordings, immediate stop included, other file kept");
process.exit(0);
