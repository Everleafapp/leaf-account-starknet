import { test } from "node:test";
import assert from "node:assert/strict";
import { mkdtempSync, readFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { LeafLedger, fileLedger } from "../src/ledger.js";

test("transaction leaves count up and run out", () => {
  const l = new LeafLedger({ epoch: 0, nextTx: 0, nextMsg: 0 });
  for (let i = 0; i < 15; i++) assert.equal(l.take("tx", 4), i);
  assert.throws(() => l.take("tx", 4), /rotate/);
});

test("message leaves use the top sixteenth", () => {
  const l = new LeafLedger({ epoch: 0, nextTx: 0, nextMsg: 0 });
  assert.equal(l.take("msg", 4), 15);
  assert.throws(() => l.take("msg", 4));
  const m = new LeafLedger({ epoch: 0, nextTx: 0, nextMsg: 0 });
  assert.equal(m.take("msg", 10), 960);
  assert.equal(m.take("msg", 10), 961);
});

test("the ledger saves before it hands out a leaf", () => {
  const saved: number[] = [];
  const l = new LeafLedger({ epoch: 0, nextTx: 0, nextMsg: 0 }, (s) => saved.push(s.nextTx));
  l.take("tx", 4);
  assert.deepEqual(saved, [1]);
  const failing = new LeafLedger({ epoch: 0, nextTx: 0, nextMsg: 0 }, () => {
    throw new Error("disk full");
  });
  assert.throws(() => failing.take("tx", 4), /disk full/);
  assert.equal(failing.state.nextTx, 0);
});

test("sync with the chain never goes backwards", () => {
  const l = new LeafLedger({ epoch: 0, nextTx: 5, nextMsg: 0 });
  l.syncChain(0, 3);
  assert.equal(l.state.nextTx, 5);
  l.syncChain(0, 9);
  assert.equal(l.state.nextTx, 9);
  l.syncChain(1, 2);
  assert.deepEqual(l.state, { epoch: 1, nextTx: 2, nextMsg: 0 });
  assert.throws(() => l.syncChain(0, 0));
  assert.throws(() => l.newEpoch(1));
  l.newEpoch(2);
  assert.deepEqual(l.state, { epoch: 2, nextTx: 0, nextMsg: 0 });
});

test("file ledger survives a restart", () => {
  const p = join(mkdtempSync(join(tmpdir(), "leaf-ledger-")), "ledger.json");
  const a = fileLedger(p);
  a.take("tx", 4);
  a.take("tx", 4);
  a.take("msg", 4);
  const b = fileLedger(p);
  assert.deepEqual(b.state, { epoch: 0, nextTx: 2, nextMsg: 16 });
  assert.equal(b.take("tx", 4), 2);
  assert.deepEqual(JSON.parse(readFileSync(p, "utf8")), { epoch: 0, nextTx: 3, nextMsg: 16 });
});
