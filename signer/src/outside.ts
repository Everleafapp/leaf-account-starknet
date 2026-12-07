/**
 * SNIP-9 v2 outside execution for the leaf account: a relayer or paymaster submits a batch the account signed and
 * pays the fee. The account checks a TRANSACTION leaf over the SNIP-12 (revision 1) hash and burns it, so the
 * signer takes a transaction leaf for it, never a message leaf.
 */
import { CallData, hash, num, outsideExecution, OutsideExecutionVersion, typedData, type Call, type TypedData } from "starknet";
import type { LeafKeys } from "./signer.js";

export const ANY_CALLER = "0x414e595f43414c4c4552"; // 'ANY_CALLER'
export const OUTSIDE_DOMAIN_NAME = "Account.execute_from_outside";

export interface OutsideOptions {
  /** Who may submit it: a relayer/paymaster address, or ANY_CALLER. */
  caller: string;
  /** Unix seconds; valid only when execute_after < block timestamp < execute_before. */
  executeAfter: number;
  executeBefore: number;
  /** Any value the account has not used yet (see is_valid_outside_execution_nonce). */
  nonce: bigint | string;
}

/** The SNIP-12 typed data for an outside execution (starknet.js builds it; version 2). */
export function outsideTypedData(chainId: string, o: OutsideOptions, calls: Call[]): TypedData {
  return outsideExecution.getTypedData(
    chainId,
    { caller: o.caller, execute_after: o.executeAfter, execute_before: o.executeBefore },
    num.toHex(o.nonce),
    calls,
    OutsideExecutionVersion.V2,
  );
}

/** The hash the account checks: the SNIP-12 message hash of the typed data for `account`. */
export function outsideExecutionHash(chainId: string, account: string, o: OutsideOptions, calls: Call[]): bigint {
  return BigInt(typedData.getMessageHash(outsideTypedData(chainId, o, calls), account));
}

/** True for SNIP-9 typed data, which the account checks with a transaction leaf. */
export function isOutsideExecution(data: TypedData): boolean {
  return data.primaryType === "OutsideExecution" && (data.domain as { name?: unknown })?.name === OUTSIDE_DOMAIN_NAME;
}

/** Calldata of execute_from_outside_v2: the OutsideExecution struct, then the signature. */
export function executeFromOutsideCall(account: string, o: OutsideOptions, calls: Call[], signature: bigint[]): Call {
  const callsData: bigint[] = [BigInt(calls.length)];
  for (const c of calls) {
    const cd = CallData.toCalldata(c.calldata ?? []).map((x) => BigInt(x));
    callsData.push(BigInt(c.contractAddress), BigInt(hash.getSelectorFromName(c.entrypoint)), BigInt(cd.length), ...cd);
  }
  const data = [BigInt(o.caller), BigInt(o.nonce), BigInt(o.executeAfter), BigInt(o.executeBefore), ...callsData, BigInt(signature.length), ...signature];
  return { contractAddress: account, entrypoint: "execute_from_outside_v2", calldata: data.map((x) => num.toHex(x)) };
}

/** Sign an outside execution with the next transaction leaf and return the call a relayer submits. */
export function signOutsideExecution(keys: LeafKeys, chainId: string, account: string, o: OutsideOptions, calls: Call[]): { call: Call; signature: bigint[]; hash: bigint } {
  const h = outsideExecutionHash(chainId, account, o, calls);
  const signature = keys.sign(h, "tx");
  return { call: executeFromOutsideCall(account, o, calls, signature), signature, hash: h };
}
