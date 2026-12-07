/**
 * Signing with a leaf tree: raw hashes, and a starknet.js signer for the leaf account.
 *
 * Signature layout (what the account reads): [leaf, sig_0 .. sig_65, path_0 .. path_(h-1)].
 */
import { isOutsideExecution } from "./outside.js";
import { Signer, typedData, type Signature, type TypedData } from "starknet";
import { chainSecrets, seedFelt } from "./keys.js";
import type { LeafKind, LeafLedger } from "./ledger.js";
import { felt, signWithSecrets } from "./scheme.js";
import { authPath, rootOf, type LeafTree } from "./tree.js";

export class LeafKeys {
  readonly #s: bigint;
  readonly tree: LeafTree;
  readonly ledger: LeafLedger;

  constructor(seed: Uint8Array | string, tree: LeafTree, ledger: LeafLedger) {
    this.#s = seedFelt(seed);
    this.tree = tree;
    this.ledger = ledger;
    if (ledger.state.epoch !== tree.epoch) throw new Error("the ledger and the tree are for different epochs");
  }

  get root(): bigint {
    return rootOf(this.tree);
  }

  /** Sign a felt hash with the next leaf of a kind. The ledger is saved before the signature is made. */
  sign(hash: bigint | string, kind: LeafKind = "tx"): bigint[] {
    const digest = felt(hash);
    const leaf = this.ledger.take(kind, this.tree.height);
    return this.signWithLeaf(digest, leaf);
  }

  /** Sign with a given leaf. Only for tests and recovery tools: reusing a leaf can let others forge with it. */
  signWithLeaf(digest: bigint, leaf: number): bigint[] {
    const t = this.tree;
    const sks = chainSecrets(this.#s, t.epoch, leaf);
    return [BigInt(leaf), ...signWithSecrets(sks, digest, t.pubSeed, t.epoch, leaf), ...authPath(t, leaf)];
  }
}

const hex = (xs: bigint[]): string[] => xs.map((x) => "0x" + x.toString(16));

/**
 * A starknet.js signer for a leaf account. Transactions take transaction leaves; SNIP-12 messages take message
 * leaves. Every call to it uses a leaf, including fee estimates that validate the signature, so estimate with
 * `skipValidate: true` (starknet.js's default) and add the validation cost yourself (see the gas table).
 */
export class LeafStarknetSigner extends Signer {
  readonly keys: LeafKeys;

  constructor(keys: LeafKeys) {
    super("0x1"); // the STARK-curve key of the base class is never used
    this.keys = keys;
  }

  /** The account has no single public key; this returns the tree root. */
  override async getPubKey(): Promise<string> {
    return "0x" + this.keys.root.toString(16);
  }

  /**
   * SNIP-12 messages take message leaves, except SNIP-9 outside executions (starknet.js
   * `Account.getOutsideTransaction`, paymasters): the account runs those as transactions and checks a transaction
   * leaf, so they take one.
   */
  override async signMessage(data: TypedData, accountAddress: string): Promise<Signature> {
    const kind = isOutsideExecution(data) ? "tx" : "msg";
    return hex(this.keys.sign(typedData.getMessageHash(data, accountAddress), kind));
  }

  protected override async signRaw(msgHash: string): Promise<Signature> {
    return hex(this.keys.sign(msgHash, "tx"));
  }
}
