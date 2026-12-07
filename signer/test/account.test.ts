import { test } from "node:test";
import assert from "node:assert/strict";
import { hash } from "starknet";
import { executeQueuedCall, hashCalls, initCalldata, leafAccountAddress, migrateInPlaceCalls, moveAllCalls, settings } from "../src/account.js";

const init = { root: 0xabcn, height: 10, pubSeed: 0x1234n, guardian: "0x99", delay: 3600 };

test("constructor arguments", () => {
  assert.deepEqual(initCalldata(init), ["0xabc", "0xa", "0x1234", "0x99", "0xe10"]);
  assert.deepEqual(initCalldata({ root: 1n, height: 4, pubSeed: 2n }), ["0x1", "0x4", "0x2", "0x0", "0x0"]);
  assert.throws(() => initCalldata({ ...init, pubSeed: 1n << 176n }));
});

test("counterfactual address uses the root as salt by default", () => {
  const a = leafAccountAddress("0x111", init);
  assert.equal(a, hash.calculateContractAddressFromHash("0xabc", "0x111", initCalldata(init), 0));
  assert.notEqual(a, leafAccountAddress("0x111", init, 5n));
});

test("settings calls", () => {
  const c = settings.setLimit("0xa", "0xb", 2n ** 130n + 7n);
  assert.deepEqual(c, { contractAddress: "0xa", entrypoint: "set_limit", calldata: ["0xb", "0x7", "0x4"] });
  assert.deepEqual(settings.cancel("0xa", 3).calldata, ["0x3"]);
  assert.deepEqual(settings.rotateSigner("0xa", 5n, 10, 6n).calldata, ["0x5", "0xa", "0x6"]);
  assert.throws(() => settings.rotateSigner("0xa", 5n, 10, 1n << 176n));
});

test("execute_queued serializes the calls like the account", () => {
  const calls = [{ contractAddress: "0xa", entrypoint: "set_delay", calldata: ["0x0"] }];
  const c = executeQueuedCall("0xa", 2, calls);
  assert.deepEqual(c.calldata, ["0x2", "0x1", "0xa", hash.getSelectorFromName("set_delay"), "0x1", "0x0"]);
});

test("in-place migration: upgrade then initialize, signed by the old key", () => {
  const m = migrateInPlaceCalls("0xold", "0xclass", init);
  assert.equal(m[0].entrypoint, "upgrade");
  assert.deepEqual(m[0].calldata, ["0xclass"]);
  assert.equal(m[1].entrypoint, "initialize_leaf");
  assert.deepEqual(m[1].calldata, initCalldata(init));
});

test("move-all builds one transfer per token with a balance, minus the reserve", async () => {
  const balances: Record<string, [string, string]> = { "0xa1": ["0x64", "0x0"], "0xa2": ["0x0", "0x0"], "0xa3": ["0x5", "0x1"] };
  const provider = { callContract: async (c: any) => balances[c.contractAddress] } as any;
  const { calls, moved } = await moveAllCalls(provider, "0xf0", "0xb0", ["0xa1", "0xa2", "0xa3"], { "0xa1": 10n });
  assert.equal(calls.length, 2);
  assert.deepEqual(calls[0], { contractAddress: "0xa1", entrypoint: "transfer", calldata: ["0xb0", "0x5a", "0x0"] });
  assert.equal(moved["0xa3"], 2n ** 128n + 5n);
});

test("hashCalls is Poseidon over the serialized calls", () => {
  const h = hashCalls([{ contractAddress: "0xa", entrypoint: "set_delay", calldata: ["0x0"] }]);
  assert.equal(typeof h, "bigint");
  assert.notEqual(h, hashCalls([{ contractAddress: "0xa", entrypoint: "set_delay", calldata: ["0x1"] }]));
});
