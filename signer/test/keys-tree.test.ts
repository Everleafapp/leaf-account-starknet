import { test } from "node:test";
import assert from "node:assert/strict";
import { LABEL_SEED, chainSecrets, pubSeedOf, seedBytes, seedFelt, shortString, newSeed } from "../src/keys.js";
import { authPath, buildTree, buildTreeParallel, rootOf, treeFromJson, treeToJson } from "../src/tree.js";
import { SEED, testTree } from "./helpers.js";

test("short strings are Cairo short strings", () => {
  assert.equal(shortString("VALID"), 0x56414c4944n);
  assert.equal(LABEL_SEED, BigInt("0x" + Buffer.from("everleaf/sn/v1/seed").toString("hex")));
  assert.throws(() => shortString("x".repeat(32)));
});

test("seeds: 32 bytes, hex or bytes, random ones differ", () => {
  assert.deepEqual(seedBytes(SEED), new Uint8Array(32).fill(0x11));
  assert.throws(() => seedBytes("0x1234"));
  assert.throws(() => seedBytes(new Uint8Array(31)));
  assert.notDeepEqual(newSeed(), newSeed());
});

test("public seed is below 2^176 and deterministic", () => {
  const p = pubSeedOf(SEED);
  assert.ok(p < 1n << 176n);
  assert.equal(p, pubSeedOf(seedBytes(SEED)));
  assert.notEqual(p, pubSeedOf("0x" + "12".repeat(32)));
});

test("chain secrets differ per leaf and epoch", () => {
  const s = seedFelt(SEED);
  const a = chainSecrets(s, 0, 0);
  assert.equal(a.length, 66);
  assert.equal(new Set(a).size, 66);
  assert.notDeepEqual(a, chainSecrets(s, 0, 1));
  assert.notDeepEqual(a, chainSecrets(s, 1, 0));
  assert.throws(() => chainSecrets(s, 0x1000000, 0));
});

test("a tree for another epoch has another root", () => {
  assert.notEqual(rootOf(testTree(0)), rootOf(testTree(1)));
});

test("parallel build equals the single-thread build", async () => {
  const t = testTree();
  const p = await buildTreeParallel(SEED, 0, 4, { workers: 3 });
  assert.deepEqual(p.levels, t.levels);
});

test("tree JSON round trip and a tampered file is refused", () => {
  const t = testTree();
  const back = treeFromJson(treeToJson(t));
  assert.deepEqual(back.levels, t.levels);
  const o = JSON.parse(treeToJson(t));
  o.leaves[5] = "0x1";
  assert.throws(() => treeFromJson(JSON.stringify(o)), /does not match/);
});

test("auth paths and height limits", () => {
  const t = testTree();
  assert.equal(authPath(t, 0)[0], t.levels[0][1]);
  assert.equal(authPath(t, 5)[1], t.levels[1][3]);
  assert.throws(() => authPath(t, 16));
  assert.throws(() => buildTree(SEED, 0, 3));
  assert.throws(() => buildTree(SEED, 0, 21));
});
