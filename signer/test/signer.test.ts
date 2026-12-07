import { test } from "node:test";
import assert from "node:assert/strict";
import { hash, constants, transaction, typedData, type TypedData } from "starknet";
import { LeafLedger } from "../src/ledger.js";
import { LeafKeys, LeafStarknetSigner } from "../src/signer.js";
import { LEN, verify } from "../src/scheme.js";
import { rootOf } from "../src/tree.js";
import { SEED, testTree } from "./helpers.js";

function check(sig: bigint[] | string[], digest: bigint, kind: "tx" | "msg"): number {
  const t = testTree();
  const s = sig.map((x) => BigInt(x));
  assert.equal(s.length, 1 + LEN + 4);
  const leaf = Number(s[0]);
  assert.ok(verify(s.slice(1, 1 + LEN), digest, leaf, s.slice(1 + LEN), rootOf(t), t.pubSeed, 0));
  assert.ok(kind === "tx" ? leaf < 15 : leaf === 15);
  return leaf;
}

const keys = () => new LeafKeys(SEED, testTree(), new LeafLedger({ epoch: 0, nextTx: 0, nextMsg: 0 }));

test("LeafKeys signs with the next leaf, never the same one twice", () => {
  const k = keys();
  assert.equal(check(k.sign(123n), 123n, "tx"), 0);
  assert.equal(check(k.sign(123n), 123n, "tx"), 1);
  assert.equal(check(k.sign("0x456"), 0x456n, "tx"), 2);
});

test("LeafKeys refuses a ledger of another epoch and a hash that is not a felt", () => {
  assert.throws(() => new LeafKeys(SEED, testTree(), new LeafLedger({ epoch: 1, nextTx: 0, nextMsg: 0 })));
  assert.throws(() => keys().sign(2n ** 252n));
});

test("starknet.js signer: invoke transaction hash, signed with a transaction leaf", async () => {
  const k = keys();
  const signer = new LeafStarknetSigner(k);
  assert.equal(await signer.getPubKey(), "0x" + k.root.toString(16));
  const account = "0x1234";
  const calls = [{ contractAddress: "0x49d36570d4e46f48e99674bd3fcc84644ddd6b96f7c741b1562b82f9e004dc7", entrypoint: "transfer", calldata: ["0x5", "0x64", "0x0"] }];
  const details = {
    walletAddress: account,
    chainId: constants.StarknetChainId.SN_SEPOLIA,
    cairoVersion: "1" as const,
    version: "0x3" as const,
    nonce: 7,
    resourceBounds: {
      l1_gas: { max_amount: 0n, max_price_per_unit: 0n },
      l2_gas: { max_amount: 10_000_000n, max_price_per_unit: 10n ** 10n },
      l1_data_gas: { max_amount: 1000n, max_price_per_unit: 10n ** 9n },
    },
    tip: 0,
    paymasterData: [],
    accountDeploymentData: [],
    nonceDataAvailabilityMode: "L1" as const,
    feeDataAvailabilityMode: "L1" as const,
  };
  const sig = (await signer.signTransaction(calls, details)) as string[];
  const txHash = hash.calculateInvokeTransactionHash({
    ...details,
    senderAddress: account,
    compiledCalldata: transaction.getExecuteCalldata(calls, "1"),
    nonceDataAvailabilityMode: 0,
    feeDataAvailabilityMode: 0,
  } as any);
  check(sig, BigInt(txHash), "tx");
});

test("starknet.js signer: SNIP-12 messages use a message leaf", async () => {
  const k = keys();
  const signer = new LeafStarknetSigner(k);
  const td: TypedData = {
    domain: { name: "Leaf", version: "1", chainId: "SN_SEPOLIA", revision: "1" },
    types: {
      StarknetDomain: [
        { name: "name", type: "shortstring" },
        { name: "version", type: "shortstring" },
        { name: "chainId", type: "shortstring" },
        { name: "revision", type: "shortstring" },
      ],
      Note: [{ name: "text", type: "shortstring" }],
    },
    primaryType: "Note",
    message: { text: "hello" },
  };
  const sig = (await signer.signMessage(td, "0x1234")) as string[];
  check(sig, BigInt(typedData.getMessageHash(td, "0x1234")), "msg");
  assert.equal(k.ledger.state.nextTx, 0);
});
