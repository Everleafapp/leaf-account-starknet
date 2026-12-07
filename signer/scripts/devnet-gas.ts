/**
 * Measure what leaf accounts cost on a local starknet-devnet, next to the devnet's own ECDSA account.
 *
 *   starknet-devnet --seed 0 --accounts 3 --port 5050     # in another terminal
 *   scarb build                                           # in the repository root
 *   npm run gas -- [--rpc http://127.0.0.1:5050/rpc] [--mainnet-rpc URL] [--devnet-version 0.12.0] [--out FILE]
 *
 * Everything runs on the devnet; nothing is sent to a public network. The resources each transaction used (L2 gas,
 * L1 data gas, L1 gas) come from the devnet receipts. With --mainnet-rpc, the script also reads the current mainnet
 * gas prices (one block header) and prices the same resources with them. Trees of height 10, 16 and 20 are
 * "sparse": the real one-time keys of the first 32 leaves, with stand-in siblings above them, which gives the same
 * on-chain work as a full tree without building 2^20 keys.
 */
import { readFileSync, writeFileSync, mkdirSync } from "node:fs";
import { Account, RpcProvider, hash, num, uint256, type Call } from "starknet";
import { LeafLedger } from "../src/ledger.js";
import { LeafKeys, LeafStarknetSigner } from "../src/signer.js";
import { chainSecrets, pubSeedOf, seedFelt } from "../src/keys.js";
import { leafFromSecrets, treeNode, LEN } from "../src/scheme.js";
import type { LeafTree } from "../src/tree.js";
import { initCalldata, leafAccountAddress, settings, executeQueuedCall } from "../src/account.js";
import { poseidonHash } from "../src/poseidon.js";

const args = process.argv.slice(2);
const opt = (name: string, def?: string) => {
  const i = args.indexOf("--" + name);
  return i >= 0 ? args[i + 1] : def;
};
const RPC = opt("rpc", "http://127.0.0.1:5050/rpc")!;
const MAINNET = opt("mainnet-rpc");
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

/**
 * A tree of the given height where leaves 0..31 are real one-time keys and every sibling above height 5 is a
 * stand-in value. Signatures from leaves 0..31 verify against its root exactly as with a full tree.
 */
const REAL = 5;
function sparseTree(seed: string, epoch: number, height: number): LeafTree {
  const s = seedFelt(seed);
  const pubSeed = pubSeedOf(seed);
  const levels: bigint[][] = [];
  const leaves: bigint[] = [];
  for (let i = 0; i < 2 ** REAL; i++) leaves.push(leafFromSecrets(chainSecrets(s, epoch, i), pubSeed, epoch, i));
  levels.push(leaves);
  for (let h = 1; h <= height; h++) {
    const prev = levels[h - 1];
    const cur: bigint[] = [];
    if (h <= REAL) {
      for (let j = 0; j < prev.length / 2; j++) cur.push(treeNode(prev[2 * j], prev[2 * j + 1], pubSeed, epoch, h, j));
    } else {
      cur.push(treeNode(prev[0], prev[1], pubSeed, epoch, h, 0));
    }
    // stand-in right sibling for the next level up
    if (h >= REAL && h < height) cur[1] = poseidonHash(0x5354414e44494en, BigInt(h)); // "STANDIN"
    levels.push(cur);
  }
  return { pubSeed, epoch, height, levels };
}

interface Row {
  name: string;
  account: string;
  signature_felts: number;
  l2_gas: number;
  l1_data_gas: number;
  l1_gas: number;
  devnet_fee_fri: string;
  tx: string;
}
const rows: Row[] = [];

async function record(name: string, account: string, sigFelts: number, txHash: string): Promise<void> {
  const r: any = await provider.waitForTransaction(txHash);
  if (r.execution_status !== "SUCCEEDED") throw new Error(`${name}: ${r.execution_status} ${r.revert_reason ?? ""}`);
  const res = r.execution_resources;
  rows.push({
    name,
    account,
    signature_felts: sigFelts,
    l2_gas: Number(res.l2_gas),
    l1_data_gas: Number(res.l1_data_gas),
    l1_gas: Number(res.l1_gas),
    devnet_fee_fri: BigInt(r.actual_fee.amount).toString(),
    tx: txHash,
  });
  console.log(`${name.padEnd(48)} l2_gas ${String(res.l2_gas).padStart(10)}  l1_data_gas ${String(res.l1_data_gas).padStart(5)}  l1_gas ${res.l1_gas}`);
}

const transferCall = (token: string, to: string, amount: bigint): Call => {
  const u = uint256.bnToUint256(amount);
  return { contractAddress: token, entrypoint: "transfer", calldata: [to, num.toHex(u.low), num.toHex(u.high)] };
};

const details = { tip: 0n, skipValidate: false } as const;
/** Transfers measured per account. */
const RUNS = 6;

async function main(): Promise<void> {
  const spec = await rpc("starknet_specVersion", []);
  const pre = await rpc("devnet_getPredeployedAccounts");
  const funder = new Account({ provider, address: pre[0].address, signer: pre[0].private_key });
  const other = pre[1].address as string;
  console.log(`devnet RPC ${spec}, funder ${funder.address}`);

  // Declare the leaf account and the test token.
  const dLeaf = await funder.declareIfNot({ contract: artifact("LeafAccount", "contract_class"), casm: artifact("LeafAccount", "compiled_contract_class") }, details);
  if (dLeaf.transaction_hash) await provider.waitForTransaction(dLeaf.transaction_hash);
  const leafClass = dLeaf.class_hash;
  const dTok = await funder.declareAndDeploy({ contract: artifact("MockToken", "contract_class"), casm: artifact("MockToken", "compiled_contract_class") }, details);
  const token = dTok.deploy.contract_address;
  console.log(`LeafAccount class ${leafClass}, test token ${token}`);

  // Baseline: the devnet's ECDSA account transfers STRK and the test token.
  const mint = await funder.execute([{ contractAddress: token, entrypoint: "mint", calldata: [funder.address, "0xd3c21bcecceda1000000", "0x0"] }], details);
  await provider.waitForTransaction(mint.transaction_hash);
  let tx = await funder.execute([transferCall(STRK, other, 10n ** 18n)], details);
  await record("ECDSA account (devnet default): STRK transfer", "ecdsa", 2, tx.transaction_hash);
  for (let i = 1; i < RUNS; i++) {
    tx = await funder.execute([transferCall(STRK, other, 10n ** 18n + BigInt(i))], details);
    await record("ECDSA account (devnet default): STRK transfer", "ecdsa", 2, tx.transaction_hash);
  }
  tx = await funder.execute([transferCall(token, other, 10n ** 18n)], details);
  await record("ECDSA account (devnet default): token transfer", "ecdsa", 2, tx.transaction_hash);

  for (const height of [10, 16, 20]) {
    const seed = "0x" + (0x30 + height).toString(16).padStart(2, "0").repeat(32);
    const tree = sparseTree(seed, 0, height);
    const keys = new LeafKeys(seed, tree, new LeafLedger({ epoch: 0, nextTx: 0, nextMsg: 0 }));
    const init = { root: keys.root, height, pubSeed: tree.pubSeed, guardian: other, delay: 3600 };
    const address = leafAccountAddress(leafClass, init);
    const fund = await funder.execute([transferCall(STRK, address, 50n * 10n ** 18n), transferCall(token, address, 1000n * 10n ** 18n)], details);
    await provider.waitForTransaction(fund.transaction_hash);
    const acc = new Account({ provider, address, signer: new LeafStarknetSigner(keys) });
    const sigFelts = 1 + LEN + height;

    const dep = await acc.deployAccount({ classHash: leafClass, constructorCalldata: initCalldata(init), addressSalt: num.toHex(keys.root), contractAddress: address }, details);
    await record(`Leaf account h=${height}: deploy (validate + constructor)`, `leaf-h${height}`, sigFelts, dep.transaction_hash);

    // The cost of a WOTS+ check depends on the digits of the transaction hash, so take several transfers.
    for (let i = 0; i < RUNS; i++) {
      tx = await acc.execute([transferCall(STRK, other, 10n ** 18n + BigInt(i))], details);
      await record(`Leaf account h=${height}: STRK transfer`, `leaf-h${height}`, sigFelts, tx.transaction_hash);
    }
    tx = await acc.execute([transferCall(token, other, 10n ** 18n)], details);
    await record(`Leaf account h=${height}: token transfer`, `leaf-h${height}`, sigFelts, tx.transaction_hash);

    if (height === 10) {
      // The delayed path: a setting is queued, run after the delay by another account, then a large transfer is
      // queued and the guardian cancels it.
      const setLimit = [settings.setLimit(address, token, 100n * 10n ** 18n)];
      tx = await acc.execute(setLimit, details);
      await record(`Leaf account h=10: queue a setting (set_limit)`, "leaf-h10", sigFelts, tx.transaction_hash);
      await rpc("devnet_increaseTime", { time: 3600 });
      tx = await funder.execute([executeQueuedCall(address, 0, setLimit)], details);
      await record(`Anyone: execute_queued after the delay`, "ecdsa", 2, tx.transaction_hash);
      tx = await acc.execute([transferCall(token, other, 500n * 10n ** 18n)], details);
      await record(`Leaf account h=10: queue a transfer above the limit`, "leaf-h10", sigFelts, tx.transaction_hash);
      const guardian = new Account({ provider, address: pre[1].address, signer: pre[1].private_key });
      tx = await guardian.execute([settings.cancel(address, 1)], details);
      await record(`Guardian (ECDSA account): cancel`, "ecdsa", 2, tx.transaction_hash);
    }
  }

  // Price the measured resources at today's mainnet gas prices (read-only: one block header).
  let mainnet: any = null;
  if (MAINNET) {
    const r = await fetch(MAINNET, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "starknet_getBlockWithTxHashes", params: ["latest"] }),
    });
    const b = ((await r.json()) as any).result;
    mainnet = {
      block: b.block_number,
      timestamp: b.timestamp,
      l2_gas_price_fri: BigInt(b.l2_gas_price.price_in_fri).toString(),
      l1_data_gas_price_fri: BigInt(b.l1_data_gas_price.price_in_fri).toString(),
      l1_gas_price_fri: BigInt(b.l1_gas_price.price_in_fri).toString(),
    };
    try {
      const cg = await fetch("https://api.coingecko.com/api/v3/simple/price?ids=starknet&vs_currencies=usd");
      mainnet.strk_usd = ((await cg.json()) as any)?.starknet?.usd ?? null;
    } catch {
      mainnet.strk_usd = null;
    }
    for (const row of rows as (Row & { mainnet_fee_strk?: number; mainnet_fee_usd?: number })[]) {
      const fri =
        BigInt(row.l2_gas) * BigInt(mainnet.l2_gas_price_fri) +
        BigInt(row.l1_data_gas) * BigInt(mainnet.l1_data_gas_price_fri) +
        BigInt(row.l1_gas) * BigInt(mainnet.l1_gas_price_fri);
      row.mainnet_fee_strk = Number(fri) / 1e18;
      if (mainnet.strk_usd) row.mainnet_fee_usd = row.mainnet_fee_strk * mainnet.strk_usd;
    }
  }

  const date = new Date().toISOString().slice(0, 10);
  const out = opt("out", new URL(`gas/devnet-${date}.json`, root).pathname)!;
  mkdirSync(new URL("gas/", root), { recursive: true });
  const devnetVersion = opt("devnet-version") ?? null;
  writeFileSync(
    out,
    JSON.stringify({ measured_at: new Date().toISOString(), rpc_spec: spec, devnet: devnetVersion, leaf_class_hash: leafClass, mainnet_prices: mainnet, rows }, null, 2) + "\n",
  );
  console.log("wrote " + out);
}

main().catch((e) => {
  console.error(e);
  process.exit(1);
});
