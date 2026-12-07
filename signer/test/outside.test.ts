import { test } from "node:test";
import assert from "node:assert/strict";
import { hash, outsideExecution, OutsideExecutionVersion, typedData } from "starknet";
import { LeafLedger } from "../src/ledger.js";
import { LeafKeys, LeafStarknetSigner } from "../src/signer.js";
import { LEN, verify } from "../src/scheme.js";
import { rootOf } from "../src/tree.js";
import { ANY_CALLER, executeFromOutsideCall, isOutsideExecution, outsideExecutionHash, outsideTypedData, signOutsideExecution } from "../src/outside.js";
import { SEED, testTree } from "./helpers.js";

const CHAIN = "0x534e5f5345504f4c4941"; // SN_SEPOLIA
const ACCOUNT = "0x" + "ab".repeat(31);
const o = { caller: ANY_CALLER, nonce: 7n, executeAfter: 100, executeBefore: 200 };
const calls = [{ contractAddress: "0x5678", entrypoint: "transfer", calldata: ["0x99", "0x64", "0x0"] }];
const keys = () => new LeafKeys(SEED, testTree(), new LeafLedger({ epoch: 0, nextTx: 0, nextMsg: 0 }));

test("the hash is starknet.js's SNIP-12 hash of the SNIP-9 v2 typed data", () => {
  const td = outsideExecution.getTypedData(CHAIN, { caller: ANY_CALLER, execute_after: 100, execute_before: 200 }, "0x7", calls, OutsideExecutionVersion.V2);
  assert.equal(outsideExecutionHash(CHAIN, ACCOUNT, o, calls), BigInt(typedData.getMessageHash(td, ACCOUNT)));
  assert.equal(td.domain.name, "Account.execute_from_outside");
  assert.equal(String(td.domain.version), "2");
  assert.notEqual(outsideExecutionHash(CHAIN, ACCOUNT, { ...o, nonce: 8n }, calls), outsideExecutionHash(CHAIN, ACCOUNT, o, calls));
  assert.notEqual(outsideExecutionHash("0x534e5f4d41494e", ACCOUNT, o, calls), outsideExecutionHash(CHAIN, ACCOUNT, o, calls));
});

test("outside executions take a transaction leaf, other SNIP-12 messages a message leaf", async () => {
  const k = keys();
  const s = new LeafStarknetSigner(k);
  const td = outsideTypedData(CHAIN, o, calls);
  assert.ok(isOutsideExecution(td));
  const sig = (await s.signMessage(td, ACCOUNT)) as string[];
  const leaf = Number(BigInt(sig[0]));
  assert.equal(leaf, 0);
  const t = testTree();
  const b = sig.map((x) => BigInt(x));
  assert.ok(verify(b.slice(1, 1 + LEN), outsideExecutionHash(CHAIN, ACCOUNT, o, calls), leaf, b.slice(1 + LEN), rootOf(t), t.pubSeed, 0));
  // a plain message still uses the message region (leaf 15 of a 4-high tree)
  const msg = { ...td, primaryType: "Mail", domain: { ...td.domain, name: "dapp" }, types: { ...td.types, Mail: [{ name: "x", type: "felt" }] }, message: { x: 1 } };
  assert.ok(!isOutsideExecution(msg as typeof td));
  const m = (await s.signMessage(msg as typeof td, ACCOUNT)) as string[];
  assert.equal(Number(BigInt(m[0])), 15);
  assert.equal(k.ledger.state.nextTx, 1);
});

test("execute_from_outside_v2 calldata: struct, calls, then the signature", () => {
  const k = keys();
  const r = signOutsideExecution(k, CHAIN, ACCOUNT, o, calls);
  assert.equal(r.call.entrypoint, "execute_from_outside_v2");
  const d = r.call.calldata as string[];
  const sel = BigInt(hash.getSelectorFromName("transfer"));
  assert.deepEqual(d.slice(0, 10).map(BigInt), [BigInt(ANY_CALLER), 7n, 100n, 200n, 1n, 0x5678n, sel, 3n, 0x99n, 0x64n]);
  assert.equal(BigInt(d[10]), 0n);
  assert.equal(BigInt(d[11]), BigInt(r.signature.length));
  assert.equal(d.length, 12 + r.signature.length);
  assert.deepEqual(executeFromOutsideCall(ACCOUNT, o, calls, r.signature), r.call);
});
