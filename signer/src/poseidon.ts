/**
 * Starknet's Poseidon (the Hades permutation over the STARK field, width 3, 8 full and 83 partial rounds, cubic
 * S-box, MDS [[3,1,1],[1,-1,1],[1,1,-2]]), written for speed with plain BigInts. The round constants come from
 * `@scure/starknet`, and the tests check every function here against it.
 */
import { poseidonSmall } from "@scure/starknet";

export const P = 2n ** 251n + 17n * 2n ** 192n + 1n;

const RC: bigint[][] = (poseidonSmall as unknown as { roundConstants: bigint[][] }).roundConstants;
if (!RC || RC.length !== 91) throw new Error("unexpected Poseidon round constants");
const R0 = RC.map((r) => r[0]);
const R1 = RC.map((r) => r[1]);
const R2 = RC.map((r) => r[2]);

function mod(x: bigint): bigint {
  const r = x % P;
  return r < 0n ? r + P : r;
}

/** The Hades permutation. Inputs are reduced first; outputs are in [0, P). */
export function hades(a: bigint, b: bigint, c: bigint): [bigint, bigint, bigint] {
  let s0 = mod(a);
  let s1 = mod(b);
  let s2 = mod(c);
  let r = 0;
  let x: bigint;
  let t: bigint;
  // Values may grow or go negative between rounds; every S-box input is reduced first, and the output at the end.
  for (; r < 4; r++) {
    x = (s0 + R0[r]) % P;
    s0 = ((x * x) % P) * x;
    x = (s1 + R1[r]) % P;
    s1 = ((x * x) % P) * x;
    x = (s2 + R2[r]) % P;
    s2 = ((x * x) % P) * x;
    t = s0 + s1 + s2;
    s0 = t + 2n * s0;
    s1 = t - 2n * s1;
    s2 = t - 3n * s2;
  }
  s0 %= P;
  s1 %= P;
  for (; r < 87; r++) {
    s0 += R0[r];
    s1 += R1[r];
    x = (s2 + R2[r]) % P;
    s2 = (((x * x) % P) * x) % P;
    t = s0 + s1 + s2;
    s0 = t + 2n * s0;
    s1 = t - 2n * s1;
    s2 = t - 3n * s2;
  }
  for (; r < 91; r++) {
    x = (s0 + R0[r]) % P;
    s0 = ((x * x) % P) * x;
    x = (s1 + R1[r]) % P;
    s1 = ((x * x) % P) * x;
    x = (s2 + R2[r]) % P;
    s2 = ((x * x) % P) * x;
    t = s0 + s1 + s2;
    s0 = t + 2n * s0;
    s1 = t - 2n * s1;
    s2 = t - 3n * s2;
  }
  return [mod(s0), mod(s1), mod(s2)];
}

/** Starknet's two-to-one poseidon_hash(x, y) = hades(x, y, 2)[0]. */
export function poseidonHash(x: bigint, y: bigint): bigint {
  return hades(x, y, 2n)[0];
}

/** poseidon_hash_span / poseidonHashMany: sponge of rate 2, padded with 1 then 0. */
export function poseidonHashMany(values: readonly bigint[]): bigint {
  let s0 = 0n;
  let s1 = 0n;
  let s2 = 0n;
  const n = values.length;
  let i = 0;
  for (; i + 1 < n; i += 2) [s0, s1, s2] = hades(s0 + values[i], s1 + values[i + 1], s2);
  if (i < n) [s0, s1, s2] = hades(s0 + values[i], s1 + 1n, s2);
  else [s0, s1, s2] = hades(s0 + 1n, s1, s2);
  return s0;
}
