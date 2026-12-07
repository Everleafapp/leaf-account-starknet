/**
 * Keys from a 32-byte seed. The labels are fixed forever: changing one changes every key and root.
 *
 *   s       = poseidon_hash_span(["everleaf/sn/v1/seed", seed[0..16], seed[16..32]])
 *   pubSeed = poseidon_hash_span(["everleaf/sn/v1/pubseed", s]) mod 2^176
 *   leafKey = poseidon_hash_span(["everleaf/sn/v1/leaf", s, epoch, leaf])
 *   sk_i    = poseidon_hash(leafKey, i)                                     i = 0..65
 *
 * Labels are Cairo short strings. Keys of different epochs are unrelated, so one seed can grow many trees; one seed
 * belongs to one account.
 */
import { randomBytes } from "node:crypto";
import { poseidonHash, poseidonHashMany } from "./poseidon.js";
import { LEN, PUB_SEED_BOUND, MAX_EPOCH } from "./scheme.js";

/** A Cairo short string (at most 31 ASCII characters) as a felt. */
export function shortString(s: string): bigint {
  if (s.length > 31 || !/^[\x00-\x7f]*$/.test(s)) throw new Error("not a short string");
  let v = 0n;
  for (const ch of s) v = (v << 8n) + BigInt(ch.charCodeAt(0));
  return v;
}

export const LABEL_SEED = shortString("everleaf/sn/v1/seed");
export const LABEL_PUBSEED = shortString("everleaf/sn/v1/pubseed");
export const LABEL_LEAF = shortString("everleaf/sn/v1/leaf");

export function newSeed(): Uint8Array {
  return new Uint8Array(randomBytes(32));
}

export function seedBytes(seed: Uint8Array | string): Uint8Array {
  if (seed instanceof Uint8Array) {
    if (seed.length !== 32) throw new Error("a seed is 32 bytes");
    return seed;
  }
  const h = seed.startsWith("0x") ? seed.slice(2) : seed;
  if (!/^[0-9a-fA-F]{64}$/.test(h)) throw new Error("a seed is 32 bytes of hex");
  return Uint8Array.from(Buffer.from(h, "hex"));
}

function toBig(b: Uint8Array): bigint {
  let v = 0n;
  for (const x of b) v = (v << 8n) + BigInt(x);
  return v;
}

/** The secret felt every key derives from. */
export function seedFelt(seed: Uint8Array | string): bigint {
  const b = seedBytes(seed);
  return poseidonHashMany([LABEL_SEED, toBig(b.subarray(0, 16)), toBig(b.subarray(16, 32))]);
}

/** The account's public seed (below 2^176). Public. */
export function pubSeedOf(seed: Uint8Array | string): bigint {
  return poseidonHashMany([LABEL_PUBSEED, seedFelt(seed)]) % PUB_SEED_BOUND;
}

/** The 66 chain secrets of one leaf. Secret: never log or send these. */
export function chainSecrets(s: bigint, epoch: number, leaf: number): bigint[] {
  if (!Number.isInteger(epoch) || epoch < 0 || epoch > MAX_EPOCH) throw new Error("epoch out of range");
  if (!Number.isInteger(leaf) || leaf < 0) throw new Error("leaf out of range");
  const lk = poseidonHashMany([LABEL_LEAF, s, BigInt(epoch), BigInt(leaf)]);
  const out: bigint[] = [];
  for (let i = 0; i < LEN; i++) out.push(poseidonHash(lk, BigInt(i)));
  return out;
}
