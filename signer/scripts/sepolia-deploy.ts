/**
 * Declare the LeafAccount class on Starknet Sepolia and, optionally, deploy one leaf account. Testnet only: the
 * script refuses any chain id but SN_SEPOLIA.
 *
 *   scarb build
 *   export SEPOLIA_RPC=https://...                    # a Starknet Sepolia RPC (spec 0.10)
 *   export DEPLOYER_ADDRESS=0x... DEPLOYER_KEY=0x...  # an ordinary funded Sepolia account that pays to declare
 *   npm run sepolia -- declare                        # prints the class hash; compare with `npm run class-hash`
 *   npm run sepolia -- account --height 10 --ledger ./ledger-sepolia.json [--seed-file ./sepolia.seed]
 *
 * `declare` is idempotent (declareIfNot). `account` makes (or reuses) a seed file, builds the tree, prints the
 * counterfactual address and stops until that address holds STRK; run it again after sending STRK there and it
 * deploys. The seed file is a secret: it stays on this machine, never in the repository (.gitignore covers the
 * default names). Keys come only from the environment; nothing is written to the repository but runs/ notes
 * with public data (class hash, transaction hashes).
 *
 * Getting Sepolia STRK needs a faucet; this script does not use one.
 */
import { readFileSync, writeFileSync, existsSync, mkdirSync } from "node:fs";
import { Account, RpcProvider, constants, hash, num } from "starknet";
import { fileLedger } from "../src/ledger.js";
import { LeafKeys, LeafStarknetSigner } from "../src/signer.js";
import { buildTree } from "../src/tree.js";
import { newSeed } from "../src/keys.js";
import { initCalldata, leafAccountAddress } from "../src/account.js";

const args = process.argv.slice(2);
const cmd = args[0];
const opt = (name: string, def?: string) => {
  const i = args.indexOf("--" + name);
  return i >= 0 ? args[i + 1] : def;
};
const env = (k: string): string => {
  const v = process.env[k];
  if (!v) throw new Error(`set ${k}`);
  return v;
};
const STRK = "0x04718f5a0fc34cc1af16a1cdee98ffb20c31f5cd61d6ab07201858f4287c938d";
const root = new URL("../../../", import.meta.url);
const artifact = (kind: string) => JSON.parse(readFileSync(new URL(`target/dev/leaf_account_LeafAccount.${kind}.json`, root), "utf8"));

function note(name: string, data: object): void {
  const dir = new URL("runs/", root);
  mkdirSync(dir, { recursive: true });
  const file = `sepolia-${name}-${new Date().toISOString().slice(0, 10)}.json`;
  writeFileSync(new URL(file, dir), JSON.stringify({ network: "starknet-sepolia", ...data }, null, 2) + "\n");
  console.log(`wrote runs/${file}`);
}

async function main(): Promise<void> {
  if (cmd !== "declare" && cmd !== "account") throw new Error("usage: sepolia-deploy declare | account --height N --ledger FILE [--seed-file FILE]");
  const provider = new RpcProvider({ nodeUrl: env("SEPOLIA_RPC") });
  const chainId = await provider.getChainId();
  if (chainId !== constants.StarknetChainId.SN_SEPOLIA) throw new Error(`refusing: chain id ${chainId} is not SN_SEPOLIA`);

  const sierra = artifact("contract_class");
  const casm = artifact("compiled_contract_class");
  const classHash = hash.computeContractClassHash(sierra);

  if (cmd === "declare") {
    const deployer = new Account({ provider, address: env("DEPLOYER_ADDRESS"), signer: env("DEPLOYER_KEY") });
    const d = await deployer.declareIfNot({ contract: sierra, casm });
    if (d.transaction_hash) await provider.waitForTransaction(d.transaction_hash);
    if (BigInt(d.class_hash) !== BigInt(classHash)) throw new Error(`declared ${d.class_hash}, local build is ${classHash}`);
    console.log(`LeafAccount class ${classHash} ${d.transaction_hash ? `declared in ${d.transaction_hash}` : "was already declared"}`);
    note("declare", { class_hash: classHash, declare_tx: d.transaction_hash || null });
    return;
  }

  // account
  const height = Number(opt("height", "10"));
  const seedFile = opt("seed-file", "sepolia.seed")!;
  const ledgerFile = opt("ledger", "ledger-sepolia.json")!;
  if (!existsSync(seedFile)) {
    writeFileSync(seedFile, Buffer.from(newSeed()).toString("hex") + "\n", { mode: 0o600 });
    console.log(`new seed written to ${seedFile} (keep it secret, keep a backup)`);
  }
  const seed = readFileSync(seedFile, "utf8").trim();
  console.log(`building a tree of height ${height}…`);
  const tree = buildTree(seed, 0, height);
  const keys = new LeafKeys(seed, tree, fileLedger(ledgerFile));
  const guardian = opt("guardian", "0x0")!;
  const init = { root: keys.root, height, pubSeed: tree.pubSeed, guardian, delay: Number(opt("delay", "86400")) };
  const address = leafAccountAddress(classHash, init);
  const r = await provider.callContract({ contractAddress: STRK, entrypoint: "balance_of", calldata: [address] });
  const bal = BigInt(r[0]) + (BigInt(r[1]) << 128n);
  console.log(`leaf account address ${address}, STRK balance ${bal}`);
  if (bal === 0n) {
    console.log("send Sepolia STRK to that address, then run this again to deploy");
    return;
  }
  const acc = new Account({ provider, address, signer: new LeafStarknetSigner(keys) });
  const dep = await acc.deployAccount(
    { classHash, constructorCalldata: initCalldata(init), addressSalt: num.toHex(keys.root), contractAddress: address },
    { skipValidate: false },
  );
  const rc: any = await provider.waitForTransaction(dep.transaction_hash);
  console.log(`deployed: ${rc.execution_status} in ${dep.transaction_hash}`);
  note("account", { class_hash: classHash, tree_height: height, deploy_tx: dep.transaction_hash, status: rc.execution_status });
}

main().catch((e) => {
  console.error(`error: ${(e as Error).message}`);
  process.exit(1);
});
