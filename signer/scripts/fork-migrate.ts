/**
 * In-place migration of REAL Argent and Braavos account classes on a mainnet fork (starknet-devnet --fork-network).
 *
 *   starknet-devnet --fork-network <mainnet RPC> --seed 0 --accounts 3 --port 5051   # in another terminal
 *   scarb build                                                                     # in the repository root
 *   npm run fork-migrate -- [--rpc http://127.0.0.1:5051/rpc] [--blocks 40] [--out FILE]
 *
 * Everything is sent to the local fork only. The script looks back through recent mainnet blocks (read through the
 * fork) for accounts whose class is a known Argent or Braavos release, impersonates each one on the fork (devnet
 * skips __validate__ for impersonated accounts, everything else runs the real class code), sends the account's
 * own upgrade call with the LeafAccount class, then stops impersonating and proves the leaf signer now controls the
 * account by sending a real leaf-signed transaction. Results go to runs/; account addresses are not written there,
 * only the block they were found in and their class.
 */
import { readFileSync, writeFileSync, mkdirSync } from "node:fs";
import { randomBytes } from "node:crypto";
import { Account, RpcProvider, ec, num, uint256, type Call } from "starknet";
import { LeafLedger } from "../src/ledger.js";
import { LeafKeys, LeafStarknetSigner } from "../src/signer.js";
import { buildTree } from "../src/tree.js";
import { initCalldata, readSignerInfo } from "../src/account.js";

const args = process.argv.slice(2);
const opt = (name: string, def?: string) => {
  const i = args.indexOf("--" + name);
  return i >= 0 ? args[i + 1] : def;
};
const RPC = opt("rpc", "http://127.0.0.1:5051/rpc")!;
const BLOCKS = Number(opt("blocks", "40"));
const STRK = "0x04718f5a0fc34cc1af16a1cdee98ffb20c31f5cd61d6ab07201858f4287c938d";
const root = new URL("../../../", import.meta.url);
const artifact = (name: string, kind: "contract_class" | "compiled_contract_class") =>
  JSON.parse(readFileSync(new URL(`target/dev/leaf_account_${name}.${kind}.json`, root), "utf8"));
const provider = new RpcProvider({ nodeUrl: RPC });

async function rpc(method: string, params: unknown = {}): Promise<any> {
  const r = await fetch(RPC, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ jsonrpc: "2.0", id: 1, method, params }) });
  const j: any = await r.json();
  if (j.error) throw new Error(method + ": " + JSON.stringify(j.error));
  return j.result;
}

/** Account classes on Starknet mainnet (class hashes checked with starknet_getClass on 2026-12-07). */
const TARGETS = [
  // ctor: how to deploy a fresh instance on the fork when no live account of the class is found (owner = a throwaway
  // STARK key). Braavos accounts are deployed through a base class and are not deployed fresh here.
  { name: "Argent 0.3.1", classHash: "0x29927c8af6bccf3f6fda035981e765a7bdbf18a2dc0d630494f8758aa908e2b", style: "argent", ctor: "felt" },
  { name: "Argent 0.4.0", classHash: "0x36078334509b514626504edc9fb252328d1a240e4e948bef8d0c08dff45927f", style: "argent", ctor: "signer" },
  { name: "Argent 0.5.0", classHash: "0x73414441639dcd11d1846f287650a00c60c416b9d3ba45d31c651672125b2c2", style: "argent", ctor: "signer" },
  { name: "Braavos 1.0.0", classHash: "0x816dd0297efc55dc1e7559020a3a825e81ef734b558f03c83325d4da7e6253", style: "braavos", ctor: null },
] as const;
type Target = (typeof TARGETS)[number];

const norm = (h: string) => num.toHex(BigInt(h));

type Hit = { address: string; block: number; privateKey?: string };
async function findAccounts(fromBlock: number): Promise<Map<string, Hit>> {
  const found = new Map<string, Hit>();
  const seen = new Set<string>();
  for (let b = fromBlock; b > fromBlock - BLOCKS && found.size < TARGETS.length; b--) {
    const blk = await rpc("starknet_getBlockWithTxs", { block_id: { block_number: b } });
    for (const tx of blk.transactions) {
      if (tx.type !== "INVOKE" || !tx.sender_address || seen.has(tx.sender_address)) continue;
      seen.add(tx.sender_address);
      let ch: string;
      try {
        ch = norm(await rpc("starknet_getClassHashAt", { block_id: { block_number: b }, contract_address: tx.sender_address }));
      } catch {
        continue;
      }
      const t = TARGETS.find((x) => norm(x.classHash) === ch);
      if (t && !found.has(t.name)) found.set(t.name, { address: tx.sender_address, block: b });
    }
  }
  return found;
}

function migrationCalls(t: Target, address: string, leafClass: string, data: string[]): Call[] {
  if (t.style === "argent") {
    // upgrade(new_implementation, data: Array<felt252>)
    return [{ contractAddress: address, entrypoint: "upgrade", calldata: [leafClass, num.toHex(data.length), ...data] }];
  }
  // Braavos: upgrade(upgrade_to), then initialize_leaf on the new class in the same transaction
  return [
    { contractAddress: address, entrypoint: "upgrade", calldata: [leafClass] },
    { contractAddress: address, entrypoint: "initialize_leaf", calldata: data },
  ];
}

const transferCall = (to: string, amount: bigint): Call => {
  const u = uint256.bnToUint256(amount);
  return { contractAddress: STRK, entrypoint: "transfer", calldata: [to, num.toHex(u.low), num.toHex(u.high)] };
};

async function main(): Promise<void> {
  const spec = await rpc("starknet_specVersion", []);
  const head = await rpc("starknet_blockNumber", []);
  const pre = await rpc("devnet_getPredeployedAccounts");
  const funder = new Account({ provider, address: pre[0].address, signer: pre[0].private_key });
  const d = await funder.declareIfNot({ contract: artifact("LeafAccount", "contract_class"), casm: artifact("LeafAccount", "compiled_contract_class") });
  if (d.transaction_hash) await provider.waitForTransaction(d.transaction_hash);
  const leafClass = d.class_hash;
  console.log(`fork head ${head}, RPC ${spec}, LeafAccount class ${leafClass}`);

  const found = await findAccounts(head - 1);
  // Classes with no live account in the scanned blocks: deploy a fresh instance of the real class on the fork.
  for (const t of TARGETS) {
    if (found.has(t.name) || !t.ctor) continue;
    const pk = "0x" + Buffer.from(ec.starkCurve.utils.randomPrivateKey()).toString("hex"); // throwaway, fork only
    const pub = BigInt(ec.starkCurve.getStarkKey(pk));
    const calldata = t.ctor === "felt" ? [num.toHex(pub), "0x0"] : ["0x0", num.toHex(pub), "0x1"]; // Signer::Starknet(pub), guardian None
    const dep = await funder.deployContract({ classHash: t.classHash, constructorCalldata: calldata, salt: num.toHex(pub) });
    const dr: any = await provider.waitForTransaction(dep.transaction_hash);
    if (dr.execution_status !== "SUCCEEDED") throw new Error(`${t.name}: fresh deploy reverted: ${dr.revert_reason ?? ""}`);
    const there = await rpc("starknet_getClassHashAt", { block_id: "latest", contract_address: dep.contract_address });
    if (norm(there) !== norm(t.classHash)) throw new Error(`${t.name}: fresh deploy not found at ${dep.contract_address}`);
    found.set(t.name, { address: dep.contract_address, block: -1, privateKey: pk });
  }
  const results: any[] = [];
  for (const t of TARGETS) {
    const hit = found.get(t.name);
    if (!hit) {
      results.push({ class: t.name, class_hash: t.classHash, result: "no account of this class found in the blocks scanned" });
      console.log(`${t.name}: none found in the last ${BLOCKS} blocks`);
      continue;
    }
    const seed = "0x" + randomBytes(32).toString("hex"); // throwaway, never saved
    const tree = buildTree(seed, 0, 4);
    const keys = new LeafKeys(seed, tree, new LeafLedger({ epoch: 0, nextTx: 0, nextMsg: 0 }));
    const data = initCalldata({ root: keys.root, height: 4, pubSeed: tree.pubSeed, guardian: 0n, delay: 0 });
    const row: any = { class: t.name, class_hash: t.classHash, instance: hit.block < 0 ? "fresh instance deployed on the fork" : "live mainnet account", found_in_block: hit.block < 0 ? null : hit.block, upgrade_calls: migrationCalls(t, "<account>", leafClass, data).map((c) => c.entrypoint) };
    try {
      let version: string | null = null;
      try {
        const v = (await provider.callContract({ contractAddress: hit.address, entrypoint: "get_version", calldata: [] })).map((x) => BigInt(x));
        // Argent returns (major, minor, patch); Braavos a short string such as '001.000.000'
        version = v.length === 1 ? Buffer.from(v[0].toString(16).padStart(2, "0"), "hex").toString("latin1") : v.join(".");
      } catch {
        version = null;
      }
      row.get_version = version;
      // gas money on the fork only
      await rpc("devnet_mint", { address: hit.address, amount: 10 ** 20, unit: "FRI" });
      // live accounts: impersonated (no owner key); fresh instances: signed by their real owner key
      if (!hit.privateKey) await rpc("devnet_impersonateAccount", { account_address: hit.address });
      const owner = new Account({ provider, address: hit.address, signer: hit.privateKey ?? "0x1" });
      row.upgrade_signed_by = hit.privateKey ? "the account's own STARK key" : "impersonation (validation skipped)";
      const tx = await owner.execute(migrationCalls(t, hit.address, leafClass, data), { tip: 0n, skipValidate: !hit.privateKey });
      const r: any = await provider.waitForTransaction(tx.transaction_hash, { retryInterval: 500 }).catch((e) => ({ execution_status: "REVERTED", revert_reason: String(e) }));
      if (!hit.privateKey) await rpc("devnet_stopImpersonateAccount", { account_address: hit.address });
      row.upgrade_status = r.execution_status;
      if (r.execution_status !== "SUCCEEDED") {
        row.revert_reason = String(r.revert_reason ?? "").slice(0, 600);
        row.result = "refused: the upgrade reverted";
      } else {
        const ch = norm(await rpc("starknet_getClassHashAt", { block_id: "latest", contract_address: hit.address }));
        row.class_after = ch === norm(leafClass) ? "LeafAccount" : ch;
        const info = await readSignerInfo(provider, hit.address);
        row.signer_root_matches = info.root === keys.root;
        // the leaf signer now controls the real account: a leaf-signed transfer, validated normally
        const leaf = new Account({ provider, address: hit.address, signer: new LeafStarknetSigner(keys) });
        // estimate with validation on, so the bound covers the WOTS+ check (the estimate takes a leaf too)
        const t2 = await leaf.execute([transferCall(pre[1].address, 10n ** 15n)], { tip: 0n, skipValidate: false });
        const r2: any = await provider.waitForTransaction(t2.transaction_hash);
        row.leaf_signed_tx = r2.execution_status;
        row.leaf_signed_tx_l2_gas = Number(r2.execution_resources?.l2_gas ?? 0);
        // and a 2-felt ECDSA-style signature no longer validates (wrong length for a leaf signature)
        const old = new Account({ provider, address: hit.address, signer: "0x1" });
        row.old_style_signature = await old
          .execute([transferCall(pre[1].address, 1n)], { tip: 0n, skipValidate: false })
          .then(() => "ACCEPTED (unexpected)")
          .catch((e) => (String(e).includes("bad signature length") ? "refused: Leaf: bad signature length" : "refused: " + String(e).slice(0, 160)));
        row.result = row.class_after === "LeafAccount" && row.signer_root_matches && row.leaf_signed_tx === "SUCCEEDED" ? "works" : "partial";
      }
    } catch (e) {
      row.result = "error";
      row.error = String(e).replace(/\s+/g, " ").slice(-700);
    }
    console.log(`${t.name}: ${row.result}${row.revert_reason ? " (" + row.revert_reason.slice(0, 200) + ")" : ""}`);
    results.push(row);
  }

  const date = new Date().toISOString().slice(0, 10);
  const out = opt("out", new URL(`runs/fork-migrate-${date}.json`, root).pathname)!;
  mkdirSync(new URL("runs/", root), { recursive: true });
  writeFileSync(out, JSON.stringify({ run_at: new Date().toISOString(), network: "starknet-devnet fork of Starknet mainnet", fork_head: head, rpc_spec: spec, leaf_class_hash: leafClass, results }, null, 2) + "\n");
  console.log("wrote " + out);
}

main().catch((e) => {
  console.error(e);
  process.exit(1);
});
