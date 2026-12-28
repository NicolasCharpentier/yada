#!/usr/bin/env node
// Example client for the outlet (OUTLET.md): one dictation from the microphone, live in the terminal.
//   node scripts/outlet.mjs      Enter: stop right away; Ctrl+C: cancel
//   node scripts/outlet.mjs "Play the next one."      simulated dictation: this text, no microphone
// Node 22 or later, no dependency. YADA_OUTLET: another address file.
import { readFileSync } from "node:fs";
import { homedir } from "node:os";

const file = process.env.YADA_OUTLET ?? `${homedir()}/Library/Application Support/yada/outlet.json`;
const { url, token } = JSON.parse(readFileSync(file, "utf8"));
const ws = new WebSocket(url);
const send = (m) => ws.send(JSON.stringify(m));
let level = 0, stable = "", tentative = "";

function paint() {
  const bar = "▁▂▃▄▅▆▇█"[Math.min(7, Math.floor(level * 8))];
  process.stdout.write(`\x1b[H\x1b[J${bar} ${stable}\x1b[2m${tentative}\x1b[0m\n`);
}

ws.onopen = () => send({ type: "start", token, simulate: process.argv[2] });
ws.onerror = () => { console.error("Yada is not answering: is the app running?"); process.exit(1); };
ws.onclose = () => process.exit(1);
ws.onmessage = ({ data }) => {
  const m = JSON.parse(data);
  if (m.type === "level") level = m.v;
  if (m.type === "text") ({ stable, tentative } = m);
  if (m.type === "error") { console.error(m.message); if (m.end) process.exit(1); return; }
  if (m.type === "cancelled") process.exit(0);
  if (m.type === "final") { stable = m.text; tentative = ""; level = 0; paint(); process.exit(0); }
  paint();
};
process.stdin.on("data", () => send({ type: "stop" }));
process.on("SIGINT", () => send({ type: "cancel" }));
