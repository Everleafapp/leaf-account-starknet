import { test } from "node:test";
import assert from "node:assert/strict";
import { poseidonHash as refHash, poseidonHashMany as refMany, poseidonSmall } from "@scure/starknet";
import { P, hades, poseidonHash, poseidonHashMany } from "../src/poseidon.js";

const samples = [0n, 1n, 2n, P - 1n, P - 2n, 2n ** 128n, 2n ** 251n, 0x1234567890abcdefn, (P * 7n) / 13n];

test("hades matches @scure/starknet", () => {
  for (const a of samples) for (const b of samples.slice(0, 4)) {
    const ref = poseidonSmall([a, b, 7n]);
    assert.deepEqual(hades(a, b, 7n), ref);
  }
});

test("poseidonHash matches the two-to-one Starknet hash", () => {
  for (const a of samples) for (const b of samples) assert.equal(poseidonHash(a, b), refHash(a, b));
});

test("poseidonHashMany matches for 0 to 9 inputs", () => {
  for (let n = 0; n < 10; n++) {
    const xs = Array.from({ length: n }, (_, i) => samples[(i * 3) % samples.length] + BigInt(i));
    assert.equal(poseidonHashMany(xs), refMany(xs), `length ${n}`);
  }
});

test("inputs at or above P are reduced like the reference", () => {
  assert.equal(poseidonHash(P + 5n, 3n), refHash(5n, 3n));
});

test("random inputs", () => {
  let x = 0x9e3779b97f4a7c15n;
  for (let i = 0; i < 50; i++) {
    x = (x * 6364136223846793005n + 1442695040888963407n) % P;
    const y = (x * x) % P;
    assert.equal(poseidonHash(x, y), refHash(x, y));
    assert.equal(poseidonHashMany([x, y, x ^ y]), refMany([x, y, x ^ y]));
  }
});
