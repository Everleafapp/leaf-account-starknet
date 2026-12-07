import { parentPort, workerData } from "node:worker_threads";
import { leafAt } from "./tree.js";

const { s, pubSeed, epoch, from, to } = workerData as { s: string; pubSeed: string; epoch: number; from: number; to: number };
const S = BigInt("0x" + s);
const PS = BigInt("0x" + pubSeed);
const out: string[] = [];
for (let i = from; i < to; i++) out.push(leafAt(S, PS, epoch, i).toString(16));
parentPort!.postMessage(out);
