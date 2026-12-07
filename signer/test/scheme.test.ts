import { test } from "node:test";
import assert from "node:assert/strict";
import { P } from "../src/poseidon.js";
import { LEN, digits, tweak, txLeaves, verify, leafFromSignature, rootFromPath, signWithSecrets, ADRS_CHAIN } from "../src/scheme.js";
import { chainSecrets, seedFelt } from "../src/keys.js";
import { authPath, rootOf } from "../src/tree.js";
import { SEED, testTree } from "./helpers.js";

test("digits of 0: all zero, checksum 945 = 0x3b1", () => {
  const d = digits(0n);
  assert.equal(d.length, LEN);
  assert.deepEqual(d.slice(0, 63), Array(63).fill(0));
  assert.deepEqual(d.slice(63), [3, 0xb, 1]);
});

test("digits of P - 1 (the largest felt), high digit first", () => {
  const d = digits(P - 1n);
  assert.equal(d[0], 8);
  assert.deepEqual(d.slice(12, 16), [0, 1, 1, 0]);
  assert.throws(() => digits(P));
});

test("digits checksum is the sum of 15 - digit", () => {
  const d = digits(0xabcdefn);
  const csum = d.slice(0, 63).reduce((a, x) => a + 15 - x, 0);
  assert.equal(d[63] * 256 + d[64] * 16 + d[65], csum);
});

test("tweak layout", () => {
  assert.equal(tweak(1n, ADRS_CHAIN, 0, 0, 0, 0), 1n << 72n);
  assert.equal(tweak(0n, 2n, 3, 5, 7, 9), (2n << 68n) + (3n << 44n) + (5n << 20n) + (7n << 8n) + 9n);
  assert.ok(tweak((1n << 176n) - 1n, 2n, 0xffffff, 0xffffff, 0xfff, 0xff) < P);
});

test("every leaf signs and verifies; transaction and message regions", () => {
  const t = testTree();
  const s = seedFelt(SEED);
  for (let leaf = 0; leaf < 16; leaf++) {
    const digest = BigInt(1000 + leaf);
    const sig = signWithSecrets(chainSecrets(s, 0, leaf), digest, t.pubSeed, 0, leaf);
    assert.ok(verify(sig, digest, leaf, authPath(t, leaf), rootOf(t), t.pubSeed, 0));
    assert.equal(leafFromSignature(sig, digest, t.pubSeed, 0, leaf), t.levels[0][leaf]);
  }
  assert.equal(txLeaves(4), 15);
  assert.equal(txLeaves(10), 960);
});

test("verify returns false for tampering and bad ranges", () => {
  const t = testTree();
  const s = seedFelt(SEED);
  const sig = signWithSecrets(chainSecrets(s, 0, 3), 77n, t.pubSeed, 0, 3);
  const path = authPath(t, 3);
  const root = rootOf(t);
  assert.ok(!verify(sig, 78n, 3, path, root, t.pubSeed, 0));
  assert.ok(!verify(sig, 77n, 4, path, root, t.pubSeed, 0));
  assert.ok(!verify(sig, 77n, 3, path, root, t.pubSeed, 1));
  for (let i = 0; i < LEN; i += 13) {
    const bad = sig.slice();
    bad[i] = (bad[i] + 1n) % P;
    assert.ok(!verify(bad, 77n, 3, path, root, t.pubSeed, 0));
  }
  const badPath = path.slice();
  badPath[2] += 1n;
  assert.ok(!verify(sig, 77n, 3, badPath, root, t.pubSeed, 0));
  assert.ok(!verify(sig.slice(1), 77n, 3, path, root, t.pubSeed, 0));
  assert.ok(!verify(sig, 77n, 3, path.slice(1), root, t.pubSeed, 0));
  assert.ok(!verify(sig, 77n, 16, path, root, t.pubSeed, 0));
  assert.ok(!verify(sig, 77n, 3, path, root, 1n << 176n, 0));
  assert.ok(!verify(sig, P, 3, path, root, t.pubSeed, 0));
  assert.equal(rootFromPath(t.levels[0][3], 3, path, t.pubSeed, 0), root);
});
