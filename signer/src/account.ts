/**
 * Helpers for the LeafAccount contract: constructor arguments, the counterfactual address, the calls that change
 * its settings, reading its state, and moving funds from an exposed account.
 */
import { CallData, hash, num, uint256, type Call, type ProviderInterface } from "starknet";
import { checkPubSeed } from "./scheme.js";
import { poseidonHashMany } from "./poseidon.js";

export interface LeafAccountInit {
  root: bigint;
  height: number;
  pubSeed: bigint;
  /** 0 for none */
  guardian?: bigint | string;
  /** seconds; 0 runs every batch at once */
  delay?: number;
}

/** Constructor (and initialize_leaf) arguments: root, height, pub_seed, guardian, delay. */
export function initCalldata(init: LeafAccountInit): string[] {
  checkPubSeed(init.pubSeed);
  return [init.root, BigInt(init.height), init.pubSeed, BigInt(init.guardian ?? 0), BigInt(init.delay ?? 0)].map((x) => num.toHex(x));
}

/** The address a leaf account will have (salt defaults to the root). */
export function leafAccountAddress(classHash: string, init: LeafAccountInit, salt?: bigint | string): string {
  return hash.calculateContractAddressFromHash(num.toHex(salt ?? init.root), classHash, initCalldata(init), 0);
}

const selfCall = (account: string, entrypoint: string, calldata: (string | bigint | number)[]): Call => ({
  contractAddress: account,
  entrypoint,
  calldata: calldata.map((x) => num.toHex(x)),
});

/** Settings: each of these is queued for the delay when the account has one. */
export const settings = {
  setGuardian: (account: string, guardian: bigint | string) => selfCall(account, "set_guardian", [BigInt(guardian)]),
  setDelay: (account: string, seconds: number) => selfCall(account, "set_delay", [seconds]),
  setLimit: (account: string, token: string, amount: bigint) => {
    const u = uint256.bnToUint256(amount);
    return selfCall(account, "set_limit", [token, u.low, u.high]);
  },
  removeLimit: (account: string, token: string) => selfCall(account, "remove_limit", [token]),
  rotateSigner: (account: string, root: bigint, height: number, pubSeed: bigint) => {
    checkPubSeed(pubSeed);
    return selfCall(account, "rotate_signer", [root, height, pubSeed]);
  },
  upgrade: (account: string, classHash: string) => selfCall(account, "upgrade", [classHash]),
  /** Not delayed: the account (or, sent by the guardian's own account, the guardian) cancels a queued batch. */
  cancel: (account: string, id: number | bigint) => selfCall(account, "cancel", [id]),
};

/** Anyone can send this after the delay: run queued batch `id` with exactly the calls that were signed. */
export function executeQueuedCall(account: string, id: number | bigint, calls: Call[]): Call {
  return { contractAddress: account, entrypoint: "execute_queued", calldata: [num.toHex(id), ...serializeCalls(calls).map((x) => num.toHex(x))] };
}

/** Cairo serialization of Array<Call>: length, then to, selector, calldata length, calldata for each call. */
export function serializeCalls(calls: Call[]): bigint[] {
  const data: bigint[] = [BigInt(calls.length)];
  for (const c of calls) {
    const cd = CallData.toCalldata(c.calldata ?? []).map((x) => BigInt(x));
    data.push(BigInt(c.contractAddress), BigInt(hash.getSelectorFromName(c.entrypoint)), BigInt(cd.length), ...cd);
  }
  return data;
}

/**
 * Turn an existing account into a leaf account in place (same address, same funds). For accounts whose upgrade
 * entry point is `upgrade(new_class_hash)` (OpenZeppelin-style): one transaction, signed by the OLD key, that
 * replaces the class and sets the leaf signer. If the second call fails, the whole transaction reverts.
 */
export function migrateInPlaceCalls(oldAccount: string, leafClassHash: string, init: LeafAccountInit): Call[] {
  return [
    { contractAddress: oldAccount, entrypoint: "upgrade", calldata: [leafClassHash] },
    { contractAddress: oldAccount, entrypoint: "initialize_leaf", calldata: initCalldata(init) },
  ];
}

export interface SignerInfo {
  root: bigint;
  pubSeed: bigint;
  height: number;
  epoch: number;
  nextLeaf: number;
  txLeaves: number;
}

/** Read a leaf account's signer state. */
export async function readSignerInfo(provider: ProviderInterface, account: string): Promise<SignerInfo> {
  const r = (await provider.callContract({ contractAddress: account, entrypoint: "signer_info", calldata: [] })).map((x) => BigInt(x));
  if (r.length !== 6) throw new Error("not a leaf account");
  return { root: r[0], pubSeed: r[1], height: Number(r[2]), epoch: Number(r[3]), nextLeaf: Number(r[4]), txLeaves: Number(r[5]) };
}

export interface Pending {
  callsHash: bigint;
  readyAt: number;
  expiresAt: number;
  state: "none" | "queued" | "executed" | "cancelled";
}

export async function readPending(provider: ProviderInterface, account: string, id: number): Promise<Pending> {
  const r = (await provider.callContract({ contractAddress: account, entrypoint: "pending", calldata: [num.toHex(id)] })).map((x) => BigInt(x));
  const states = ["none", "queued", "executed", "cancelled"] as const;
  return { callsHash: r[0], readyAt: Number(r[1]), expiresAt: Number(r[2]), state: states[Number(r[3])] };
}

/**
 * Calls that move the whole balance of each token from `from` to `to` (one transaction, signed by `from`'s key).
 * `reserve` keeps an amount of a token behind, for example STRK for the fee of this very transaction.
 */
export async function moveAllCalls(
  provider: ProviderInterface,
  from: string,
  to: string,
  tokens: string[],
  reserve: Record<string, bigint> = {},
): Promise<{ calls: Call[]; moved: Record<string, bigint> }> {
  const calls: Call[] = [];
  const moved: Record<string, bigint> = {};
  for (const token of tokens) {
    const r = await provider.callContract({ contractAddress: token, entrypoint: "balance_of", calldata: [from] });
    const bal = uint256.uint256ToBN({ low: r[0], high: r[1] });
    const keep = reserve[token] ?? 0n;
    const amount = bal > keep ? bal - keep : 0n;
    if (amount === 0n) continue;
    const u = uint256.bnToUint256(amount);
    calls.push({ contractAddress: token, entrypoint: "transfer", calldata: [to, num.toHex(u.low), num.toHex(u.high)] });
    moved[token] = amount;
  }
  return { calls, moved };
}

/** What the account stores for a queued batch: Poseidon over the serialized calls (LeafAccount.hash_calls). */
export function hashCalls(calls: Call[]): bigint {
  return poseidonHashMany(serializeCalls(calls));
}
