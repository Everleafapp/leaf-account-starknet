/**
 * Leaf WOTS+ over Poseidon: exactly what `src/wots.cairo` verifies on-chain.
 *
 *   tweak = pubSeed * 2^72 + type * 2^68 + epoch * 2^44 + a * 2^20 + b * 2^8 + c       (pubSeed < 2^176)
 *     type 0 chain step (a = leaf, b = chain, c = step), 1 leaf (a = leaf), 2 node (a = index, b = height)
 *   chain step   x' = poseidon_hash(x, tweak)
 *   leaf         poseidon_hash_span([tweak, pk_0 .. pk_65])
 *   node         poseidon_hash_span([tweak, left, right])
 *
 * w = 16; a felt digest is 63 base-16 digits (high first) plus 3 checksum digits: 66 chains of 15 steps.
 */
import { poseidonHash, poseidonHashMany, P } from "./poseidon.js";

export const W = 16;
export const LEN1 = 63;
export const LEN2 = 3;
export const LEN = 66;
export const MIN_HEIGHT = 4;
export const MAX_HEIGHT = 20;
export const MAX_EPOCH = 0xffffff;
export const PUB_SEED_BITS = 176n;
export const PUB_SEED_BOUND = 1n << PUB_SEED_BITS;

export const ADRS_CHAIN = 0n;
export const ADRS_LEAF = 1n;
export const ADRS_NODE = 2n;

export function felt(x: bigint | number | string): bigint {
  const v = BigInt(x);
  if (v < 0n || v >= P) throw new Error("value is not a felt252");
  return v;
}

export function checkPubSeed(pubSeed: bigint): void {
  if (pubSeed < 0n || pubSeed >= PUB_SEED_BOUND) throw new Error("public seed must be below 2^176");
}

export function tweak(pubSeed: bigint, type: bigint, epoch: number, a = 0, b = 0, c = 0): bigint {
  return (
    (pubSeed << 72n) + (type << 68n) + (BigInt(epoch) << 44n) + (BigInt(a) << 20n) + (BigInt(b) << 8n) + BigInt(c)
  );
}

/** The 66 digits of a felt digest: 63 nibbles high first, then the 3 checksum digits. */
export function digits(digest: bigint): number[] {
  const d = felt(digest);
  const out: number[] = [];
  for (let i = LEN1 - 1; i >= 0; i--) out.push(Number((d >> BigInt(4 * i)) & 15n));
  let csum = 0;
  for (const x of out) csum += W - 1 - x;
  out.push((csum >> 8) & 15, (csum >> 4) & 15, csum & 15);
  return out;
}

/** Walk a chain from `start` for `steps` steps; `base` = tweak(pubSeed, ADRS_CHAIN, epoch, leaf, chain, 0). */
export function chain(x: bigint, start: number, steps: number, base: bigint): bigint {
  if (start < 0 || steps < 0 || start + steps > W - 1) throw new Error("chain step out of range");
  let v = x;
  for (let s = start; s < start + steps; s++) v = poseidonHash(v, base + BigInt(s));
  return v;
}

export function compressLeaf(pks: readonly bigint[], pubSeed: bigint, epoch: number, leaf: number): bigint {
  if (pks.length !== LEN) throw new Error("a one-time key has 66 chain ends");
  return poseidonHashMany([tweak(pubSeed, ADRS_LEAF, epoch, leaf), ...pks]);
}

export function treeNode(left: bigint, right: bigint, pubSeed: bigint, epoch: number, height: number, index: number): bigint {
  return poseidonHashMany([tweak(pubSeed, ADRS_NODE, epoch, index, height), left, right]);
}

/** The leaf (compressed public key) from the 66 chain secrets. */
export function leafFromSecrets(sks: readonly bigint[], pubSeed: bigint, epoch: number, leaf: number): bigint {
  const pks = sks.map((sk, i) => chain(sk, 0, W - 1, tweak(pubSeed, ADRS_CHAIN, epoch, leaf, i)));
  return compressLeaf(pks, pubSeed, epoch, leaf);
}

/** The 66 chain values signing `digest`. ONE USE PER LEAF. */
export function signWithSecrets(sks: readonly bigint[], digest: bigint, pubSeed: bigint, epoch: number, leaf: number): bigint[] {
  return digits(digest).map((d, i) => chain(sks[i], 0, d, tweak(pubSeed, ADRS_CHAIN, epoch, leaf, i)));
}

/** The leaf a signature recovers (equals the real leaf only for a valid signature). */
export function leafFromSignature(sig: readonly bigint[], digest: bigint, pubSeed: bigint, epoch: number, leaf: number): bigint {
  if (sig.length !== LEN) throw new Error("a signature has 66 chain values");
  const ends = digits(digest).map((d, i) => chain(felt(sig[i]), d, W - 1 - d, tweak(pubSeed, ADRS_CHAIN, epoch, leaf, i)));
  return compressLeaf(ends, pubSeed, epoch, leaf);
}

export function rootFromPath(leafHash: bigint, leaf: number, path: readonly bigint[], pubSeed: bigint, epoch: number): bigint {
  let x = leafHash;
  let idx = leaf;
  for (let h = 0; h < path.length; h++) {
    const up = idx >> 1;
    x = idx & 1 ? treeNode(path[h], x, pubSeed, epoch, h + 1, up) : treeNode(x, path[h], pubSeed, epoch, h + 1, up);
    idx = up;
  }
  return x;
}

/** Verify like the contract: false (never a throw) for bad lengths, ranges or signatures. */
export function verify(
  sig: readonly bigint[],
  digest: bigint,
  leaf: number,
  path: readonly bigint[],
  root: bigint,
  pubSeed: bigint,
  epoch: number,
): boolean {
  try {
    if (sig.length !== LEN) return false;
    const h = path.length;
    if (h < MIN_HEIGHT || h > MAX_HEIGHT) return false;
    if (!Number.isInteger(leaf) || leaf < 0 || leaf >= 2 ** h) return false;
    if (epoch < 0 || epoch > MAX_EPOCH || pubSeed < 0n || pubSeed >= PUB_SEED_BOUND) return false;
    return rootFromPath(leafFromSignature(sig, digest, pubSeed, epoch, leaf), leaf, path, pubSeed, epoch) === root;
  } catch {
    return false;
  }
}

/** Transaction leaves of a tree: all but the top sixteenth, which signs off-chain messages only. */
export function txLeaves(height: number): number {
  const total = 2 ** height;
  return total - total / 16;
}
