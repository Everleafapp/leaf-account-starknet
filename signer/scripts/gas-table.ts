/**
 * Turn a gas/devnet-<date>.json run into the README table (between the gas-devnet markers):
 *   npm run gas:table -- ../gas/devnet-2026-12-07.json
 */
import { readFileSync, writeFileSync } from "node:fs";

const file = process.argv[2];
if (!file) throw new Error("usage: gas-table <run.json>");
const run = JSON.parse(readFileSync(file, "utf8"));
const groups = new Map<string, any[]>();
for (const r of run.rows) {
  if (!groups.has(r.name)) groups.set(r.name, []);
  groups.get(r.name)!.push(r);
}
const fmt = (n: number) => Math.round(n).toLocaleString("en-US");
const mp = run.mainnet_prices;
const lines: string[] = [];
lines.push(
  `Measured ${run.measured_at.slice(0, 16).replace("T", " ")} UTC on starknet-devnet${run.devnet ? " " + run.devnet : ""} (RPC ${run.rpc_spec}) with \`npm run gas\`. ` +
    (mp
      ? `Fees use Starknet mainnet gas prices from block ${mp.block} (L2 gas ${(Number(mp.l2_gas_price_fri) / 1e9).toFixed(2)} gFRI, ` +
        `L1 data gas ${(Number(mp.l1_data_gas_price_fri) / 1e9).toFixed(2)} gFRI)` +
        (mp.strk_usd ? ` and STRK at $${mp.strk_usd} (CoinGecko).` : ".")
      : "No mainnet prices were read."),
);
lines.push("");
lines.push("| Transaction | Signature (felts) | Runs | L2 gas: mean (min to max) | L1 data gas | Fee at mainnet prices (mean) |");
lines.push("|---|---|---|---|---|---|");
for (const [name, rs] of groups) {
  const l2 = rs.map((r) => r.l2_gas as number);
  const mean = l2.reduce((a, b) => a + b, 0) / l2.length;
  const range = rs.length > 1 ? ` (${fmt(Math.min(...l2))} to ${fmt(Math.max(...l2))})` : "";
  const data = [...new Set(rs.map((r) => r.l1_data_gas))].join(" / ");
  let fee = "-";
  if (rs[0].mainnet_fee_strk !== undefined) {
    const strk = rs.reduce((a: number, r: any) => a + r.mainnet_fee_strk, 0) / rs.length;
    const usd = rs[0].mainnet_fee_usd !== undefined ? rs.reduce((a: number, r: any) => a + r.mainnet_fee_usd, 0) / rs.length : undefined;
    fee = `${strk.toFixed(4)} STRK` + (usd !== undefined ? ` ($${usd.toFixed(4)})` : "");
  }
  lines.push(`| ${name} | ${rs[0].signature_felts} | ${rs.length} | ${fmt(mean)}${range} | ${data} | ${fee} |`);
}
const table = lines.join("\n");
const readme = new URL("../../../README.md", import.meta.url);
const text = readFileSync(readme, "utf8");
const a = "<!-- gas-devnet:start -->";
const b = "<!-- gas-devnet:end -->";
if (text.includes(a) && text.includes(b)) {
  writeFileSync(readme, text.slice(0, text.indexOf(a) + a.length) + "\n" + table + "\n" + text.slice(text.indexOf(b)));
  console.log("README table updated");
} else {
  console.log(table);
}
