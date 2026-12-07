/**
 * Print the LeafAccount class hash (Sierra) and compiled class hash (CASM) of the local build, so anyone can check
 * that a declared class is this source.
 *
 *   scarb build                      # Scarb 2.22.0, as pinned in Scarb.toml / the CI file
 *   npm run class-hash               # in signer/
 *   npm run class-hash -- --check 0x…  # exit 1 unless the Sierra class hash equals the given one
 *
 * The class hash depends only on the Sierra program, its ABI and entry points, so the same source, the same
 * Scarb.lock and the same Scarb version give the same hash on any machine. The script also prints the Scarb
 * version that made the build when it can find it.
 */
import { readFileSync } from "node:fs";
import { execFileSync } from "node:child_process";
import { hash } from "starknet";

const args = process.argv.slice(2);
const i = args.indexOf("--check");
const want = i >= 0 ? args[i + 1] : undefined;
const root = new URL("../../../", import.meta.url);
const read = (kind: string) => JSON.parse(readFileSync(new URL(`target/dev/leaf_account_LeafAccount.${kind}.json`, root), "utf8"));

const sierra = read("contract_class");
const casm = read("compiled_contract_class");
const classHash = hash.computeContractClassHash(sierra);
const compiledClassHash = hash.computeCompiledClassHash(casm);
let scarb = "unknown";
try {
  scarb = execFileSync("scarb", ["--version"], { encoding: "utf8" }).split("\n")[0].trim();
} catch {
  /* scarb not on PATH */
}
console.log(JSON.stringify({ contract: "LeafAccount", class_hash: classHash, compiled_class_hash: compiledClassHash, scarb }, null, 2));
if (want !== undefined) {
  const same = BigInt(want) === BigInt(classHash);
  console.error(same ? "class hash matches" : `class hash differs: built ${classHash}, expected ${want}`);
  if (!same) process.exit(1);
}
