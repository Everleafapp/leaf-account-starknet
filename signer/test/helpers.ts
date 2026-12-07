import { buildTree, type LeafTree } from "../src/tree.js";

export const SEED = "0x" + "11".repeat(32);
const cache = new Map<string, LeafTree>();

/** A 4-high test tree (16 leaves), built once per process. */
export function testTree(epoch = 0, seed = SEED): LeafTree {
  const k = seed + "/" + epoch;
  if (!cache.has(k)) cache.set(k, buildTree(seed, epoch, 4));
  return cache.get(k)!;
}
