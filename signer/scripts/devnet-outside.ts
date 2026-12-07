/**
 * SNIP-9 v2 outside execution end to end on a local starknet-devnet: a leaf account signs a batch, a relayer (the
 * devnet's ECDSA account) submits it with execute_from_outside_v2 and pays the fee.
 *
 *   starknet-devnet --seed 0 --accounts 3 --port 5050     # in another terminal
 *   scarb build                                           # in the repository root
 *   npm run outside -- [--rpc http://127.0.0.1:5050/rpc] [--out FILE]
 *
 * Checks, in order: a relayed transfer lands and the leaf account pays no fee; the same signed request cannot be
 * replayed (nonce); a request for another caller is refused; an expired request is refused; a request whose
 * calls were changed after signing is refused; and the account's own transactions still work afterwards (the
 * outside execution burned a transaction leaf, so the next transaction uses the next leaf). Nothing touches a public
 * network. Writes runs/devnet-outside-<date>.json (devnet addresses only).
 */
import { readFileSync, writeFileSync, mkdirSync } from "node:fs";
import { Account, RpcProvider, num, uint256, type Call } from "starknet";
import { LeafLedger } from "../src/ledger.js";
import { LeafKeys, LeafStarknetSigner } from "../src/signer.js";
import { buildTree } from "../src/tree.js";
import { initCalldata, leafAccountAddress, readSignerInfo } from "../src/account.js";
import { ANY_CALLER, executeFromOutsideCall, signOutsideExecution, type OutsideOptions } from "../src/outside.js";

const args = process.argv.slice(2);
const opt = (name: string, def?: string) => {
  const i = args.indexOf("--" + name);
  return i >= 0 ? args[i + 1] : def;
};
const RPC = opt("rpc", "http://127.0.0.1:5050/rpc")!;
const STRK = "0x04718f5a0fc34cc1af16a1cdee98ffb20c31f5cd61d6ab07201858f4287c938d";
const root = new URL("../../../", import.meta.url);
const artifact = (name: string, kind: "contract_class" | "compiled_contract_class") =>
  JSON.parse(readFileSync(new URL(`target/dev/leaf_account_${name}.${kind}.json`, root), "utf8"));
const provider = new RpcProvider({ nodeUrl: RPC });
const details = { tip: 0n, skipValidate: false } as const;

async function rpc(method: string, params: unknown = {}): Promise<any> {
  const r = await fetch(RPC, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ jsonrpc: "2.0", id: 1, method, params }) });
  const j: any = await r.json();
  if (j.error) throw new Error(method + ": " + JSON.stringify(j.error));
  return j.result;
}

const transferCall = (to: string, amount: bigint): Call => {
  const u = uint256.bnToUint256(amount);
  return { contractAddress: STRK, entrypoint: "transfer", calldata: [to, num.toHex(u.low), num.toHex(u.high)] };
};

async function balance(addr: string): Promise<bigint> {
  const r = await provider.callContract({ contractAddress: STRK, entrypoint: "balance_of", calldata: [addr] });
  return BigInt(r[0]) + (BigInt(r[1]) << 128n);
}

interface Check {
  name: string;
  expected: "succeeds" | "refused";
  result: "succeeds" | "refused";
  reason?: string;
  l2_gas?: number;
  pass: boolean;
}
const checks: Check[] = [];

/** Submit a call from the relayer; returns the receipt or the refusal text. */
async function submit(relayer: Account, call: Call): Promise<{ ok: true; receipt: any } | { ok: false; reason: string }> {
  try {
    const tx = await relayer.execute([call], details);
    const r: any = await provider.waitForTransaction(tx.transaction_hash);
    if (r.execution_status === "SUCCEEDED") return { ok: true, receipt: r };
    return { ok: false, reason: String(r.revert_reason ?? r.execution_status) };
  } catch (e) {
    return { ok: false, reason: (e as Error).message };
  }
}

function shortReason(s: string): string {
  const m = s.match(/Leaf: [a-z_ <>=]+/i) ?? s.match(/'([^']{3,40})'/);
  return m ? m[0] : s.slice(0, 120);
}

async function expect(name: string, expected: Check["expected"], relayer: Account, call: Call, mustContain?: string): Promise<any> {
  const r = await submit(relayer, call);
  const result = r.ok ? "succeeds" : "refused";
  const reason = r.ok ? undefined : shortReason(r.reason);
  const pass = result === expected && (r.ok || !mustContain || r.reason.includes(mustContain));
  const c: Check = { name, expected, result, pass, ...(reason ? { reason } : {}) };
  if (r.ok) c.l2_gas = Number(r.receipt.execution_resources.l2_gas);
  checks.push(c);
  console.log(`${pass ? "ok  " : "FAIL"} ${name}: ${result}${reason ? ` (${reason})` : ""}`);
  return r.ok ? r.receipt : null;
}

async function main(): Promise<void> {
  const spec = await rpc("starknet_specVersion", []);
  const chainId = await provider.getChainId();
  const pre = await rpc("devnet_getPredeployedAccounts");
  const funder = new Account({ provider, address: pre[0].address, signer: pre[0].private_key });
  const relayer = new Account({ provider, address: pre[1].address, signer: pre[1].private_key });
  const stranger = new Account({ provider, address: pre[2].address, signer: pre[2].private_key });
  const recipient = pre[2].address as string;

  const d = await funder.declareIfNot({ contract: artifact("LeafAccount", "contract_class"), casm: artifact("LeafAccount", "compiled_contract_class") }, details);
  if (d.transaction_hash) await provider.waitForTransaction(d.transaction_hash);
  const leafClass = d.class_hash;
  console.log(`devnet RPC ${spec}, LeafAccount class ${leafClass}`);

  // A fresh leaf account, height 6 (64 one-time keys), throwaway seed made here.
  const seed = crypto.getRandomValues(new Uint8Array(32));
  const tree = buildTree(seed, 0, 6);
  const keys = new LeafKeys(seed, tree, new LeafLedger({ epoch: 0, nextTx: 0, nextMsg: 0 }));
  const init = { root: keys.root, height: 6, pubSeed: tree.pubSeed, guardian: pre[0].address as string, delay: 3600 };
  const address = leafAccountAddress(leafClass, init);
  const fund = await funder.execute([transferCall(address, 20n * 10n ** 18n)], details);
  await provider.waitForTransaction(fund.transaction_hash);
  const acc = new Account({ provider, address, signer: new LeafStarknetSigner(keys) });
  const dep = await acc.deployAccount({ classHash: leafClass, constructorCalldata: initCalldata(init), addressSalt: num.toHex(keys.root), contractAddress: address }, details);
  await provider.waitForTransaction(dep.transaction_hash);

  const now = Number((await provider.getBlock("latest")).timestamp);
  const window = (nonce: bigint, caller = ANY_CALLER): OutsideOptions => ({ caller, nonce, executeAfter: now - 60, executeBefore: now + 3600 });
  const amount = 10n ** 18n;

  // 1. A relayed transfer: the relayer pays, the leaf account only loses the amount.
  const before = { acc: await balance(address), to: await balance(recipient) };
  const o1 = window(1n);
  const s1 = signOutsideExecution(keys, chainId, address, o1, [transferCall(recipient, amount)]);
  const r1 = await expect("relayed transfer (any caller)", "succeeds", relayer, s1.call);
  const after = { acc: await balance(address), to: await balance(recipient) };
  const paidNoFee = before.acc - after.acc === amount && after.to - before.to === amount;
  checks.push({ name: "leaf account paid the amount and no fee", expected: "succeeds", result: paidNoFee ? "succeeds" : "refused", pass: paidNoFee });
  console.log(`${paidNoFee ? "ok  " : "FAIL"} leaf account paid the amount and no fee`);

  // 2. The same signed request again: refused by the nonce.
  await expect("replay of the same request", "refused", relayer, s1.call, "duplicated nonce");

  // 3. A request bound to the relayer, submitted by someone else.
  const o3 = window(3n, relayer.address);
  const s3 = signOutsideExecution(keys, chainId, address, o3, [transferCall(recipient, amount)]);
  await expect("request for another caller", "refused", stranger, s3.call, "invalid outside caller");
  await expect("the same request from its named caller", "succeeds", relayer, s3.call);

  // 4. Expired.
  const o4: OutsideOptions = { caller: ANY_CALLER, nonce: 4n, executeAfter: now - 7200, executeBefore: now - 3600 };
  const s4 = signOutsideExecution(keys, chainId, address, o4, [transferCall(recipient, amount)]);
  await expect("expired request", "refused", relayer, s4.call, "now >= execute_before");

  // 5. Calls changed after signing (larger amount, same signature).
  const o5 = window(5n);
  const s5 = signOutsideExecution(keys, chainId, address, o5, [transferCall(recipient, amount)]);
  const tampered = executeFromOutsideCall(address, o5, [transferCall(recipient, 5n * amount)], s5.signature);
  await expect("calls changed after signing", "refused", relayer, tampered);

  // 6. The same flow through starknet.js: getOutsideTransaction on the leaf account, executeFromOutside by the relayer.
  try {
    const ot = await acc.getOutsideTransaction(
      { caller: relayer.address, execute_after: now - 60, execute_before: now + 3600, nonce: "0x6" } as any,
      [transferCall(recipient, amount)],
    );
    const tx = await relayer.executeFromOutside(ot, details);
    const r: any = await provider.waitForTransaction(tx.transaction_hash);
    const ok = r.execution_status === "SUCCEEDED";
    checks.push({ name: "starknet.js getOutsideTransaction + executeFromOutside", expected: "succeeds", result: ok ? "succeeds" : "refused", pass: ok, ...(ok ? { l2_gas: Number(r.execution_resources.l2_gas) } : { reason: shortReason(String(r.revert_reason)) }) });
    console.log(`${ok ? "ok  " : "FAIL"} starknet.js getOutsideTransaction + executeFromOutside`);
  } catch (e) {
    checks.push({ name: "starknet.js getOutsideTransaction + executeFromOutside", expected: "succeeds", result: "refused", pass: false, reason: shortReason((e as Error).message) });
    console.log(`FAIL starknet.js getOutsideTransaction + executeFromOutside: ${(e as Error).message.slice(0, 300)}`);
  }

  // 7. The account's own transaction still works and uses the next leaf.
  const info = await readSignerInfo(provider, address);
  let own = false;
  try {
    const tx = await acc.execute([transferCall(recipient, amount)], details);
    const r: any = await provider.waitForTransaction(tx.transaction_hash);
    own = r.execution_status === "SUCCEEDED";
  } catch {
    own = false;
  }
  checks.push({ name: "account's own transaction after outside executions", expected: "succeeds", result: own ? "succeeds" : "refused", pass: own });
  console.log(`${own ? "ok  " : "FAIL"} account's own transaction after outside executions`);

  const out = {
    what: "SNIP-9 v2 outside execution on a local starknet-devnet",
    date: new Date().toISOString().slice(0, 10),
    devnet_rpc_spec: spec,
    leaf_account_class: leafClass,
    tree_height: 6,
    leaves_used_before_last_tx: info,
    relayed_transfer_l2_gas: r1 ? Number(r1.execution_resources.l2_gas) : null,
    checks,
    all_pass: checks.every((c) => c.pass),
  };
  const dir = new URL("runs/", root);
  mkdirSync(dir, { recursive: true });
  const file = new URL(`devnet-outside-${out.date}.json`, dir);
  writeFileSync(file, JSON.stringify(out, (_k, v) => (typeof v === "bigint" ? v.toString() : v), 2) + "\n");
  console.log(`wrote runs/devnet-outside-${out.date}.json, all pass: ${out.all_pass}`);
  if (!out.all_pass) process.exit(1);
}

main().catch((e) => {
  console.error(e);
  process.exit(1);
});
