/**
 * Which leaves have signed. A one-time key must never sign twice, so the ledger hands out each leaf once and saves
 * itself BEFORE the signature leaves the signer. Transaction leaves count up from 0; message leaves (the top
 * sixteenth of the tree) count up from their own start. The account also refuses used transaction leaves on-chain;
 * message leaves are only protected by this ledger.
 */
import { closeSync, existsSync, fsyncSync, openSync, readFileSync, renameSync, writeSync } from "node:fs";
import { txLeaves } from "./scheme.js";

export interface LedgerState {
  epoch: number;
  nextTx: number;
  nextMsg: number;
}

export type LeafKind = "tx" | "msg";

export class LeafLedger {
  #state: LedgerState;
  #save: (s: LedgerState) => void;

  constructor(state: LedgerState, save: (s: LedgerState) => void = () => {}) {
    this.#state = { ...state };
    this.#save = save;
  }

  get state(): LedgerState {
    return { ...this.#state };
  }

  /** Take the next unused leaf of a kind and save the ledger. Throws when the region is used up. */
  take(kind: LeafKind, height: number): number {
    const total = 2 ** height;
    const txEnd = txLeaves(height);
    const s = { ...this.#state };
    let leaf: number;
    if (kind === "tx") {
      leaf = s.nextTx;
      if (leaf >= txEnd) throw new Error("no transaction leaves left: rotate the signer to a new tree");
      s.nextTx = leaf + 1;
    } else {
      leaf = Math.max(s.nextMsg, txEnd);
      if (leaf >= total) throw new Error("no message leaves left: rotate the signer to a new tree");
      s.nextMsg = leaf + 1;
    }
    this.#save(s);
    this.#state = s;
    return leaf;
  }

  /** Never go below what the chain already used (for example after signing on another device). */
  syncChain(epoch: number, nextLeaf: number): void {
    const s = { ...this.#state };
    if (epoch > s.epoch) {
      s.epoch = epoch;
      s.nextTx = nextLeaf;
      s.nextMsg = 0;
    } else if (epoch === s.epoch) {
      s.nextTx = Math.max(s.nextTx, nextLeaf);
    } else {
      throw new Error("the chain is at an older epoch than this ledger");
    }
    this.#save(s);
    this.#state = s;
  }

  /** Start a new tree (after `rotate_signer` ran on-chain). */
  newEpoch(epoch: number): void {
    if (epoch <= this.#state.epoch) throw new Error("epochs only go up");
    const s = { epoch, nextTx: 0, nextMsg: 0 };
    this.#save(s);
    this.#state = s;
  }
}

/** A ledger kept in a JSON file, written atomically (temp file, fsync, rename) on every change. */
export function fileLedger(path: string, initial: LedgerState = { epoch: 0, nextTx: 0, nextMsg: 0 }): LeafLedger {
  const state = existsSync(path) ? (JSON.parse(readFileSync(path, "utf8")) as LedgerState) : initial;
  const save = (s: LedgerState) => {
    const tmp = path + ".tmp";
    const fd = openSync(tmp, "w", 0o600);
    try {
      writeSync(fd, JSON.stringify(s) + "\n");
      fsyncSync(fd);
    } finally {
      closeSync(fd);
    }
    renameSync(tmp, path);
  };
  if (!existsSync(path)) save(state);
  return new LeafLedger(state, save);
}
