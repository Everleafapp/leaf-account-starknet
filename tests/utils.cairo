use leaf_account::interface::{
    ILeafAccountDispatcher, ILeafAccountSafeDispatcher, ISRC6Dispatcher, ISRC6SafeDispatcher,
    ISRC6SafeDispatcherTrait,
};
use leaf_account::mocks::token::{IMockTokenDispatcher, IMockTokenDispatcherTrait};
use snforge_std::{
    CheatSpan, ContractClass, ContractClassTrait, DeclareResultTrait, cheat_caller_address, declare,
    start_cheat_block_timestamp_global, start_cheat_signature, start_cheat_transaction_hash,
    stop_cheat_signature, stop_cheat_transaction_hash,
};
use starknet::account::Call;
use starknet::{ContractAddress, SyscallResult};
use crate::signer::{TestTree, build, root, sign};

pub const SEED: felt252 = 'account seed';
pub const PUB_SEED: felt252 = 'account pub seed';
pub const HEIGHT: u32 = 4;
pub const DELAY: u64 = 3600;
pub const T0: u64 = 1_800_000_000;

pub fn guardian() -> ContractAddress {
    'guardian'.try_into().unwrap()
}
pub fn alice() -> ContractAddress {
    'alice'.try_into().unwrap()
}
pub fn stranger() -> ContractAddress {
    'stranger'.try_into().unwrap()
}
pub fn zero() -> ContractAddress {
    0.try_into().unwrap()
}

#[derive(Drop, Clone)]
pub struct Setup {
    pub account: ContractAddress,
    pub tree: TestTree,
    pub token: ContractAddress,
    pub class: ContractClass,
}

pub fn tree0() -> TestTree {
    build(SEED, PUB_SEED, 0, HEIGHT)
}

pub fn account_class() -> ContractClass {
    *declare("LeafAccount").unwrap().contract_class()
}

pub fn deploy_token() -> ContractAddress {
    let c = declare("MockToken").unwrap().contract_class();
    let (addr, _) = c.deploy(@array![]).unwrap();
    addr
}

pub fn ctor_args(root: felt252, guardian: ContractAddress, delay: u64) -> Array<felt252> {
    array![root, HEIGHT.into(), PUB_SEED, guardian.into(), delay.into()]
}

/// A leaf account with a 4-high tree (15 transaction leaves, 1 message leaf), a guardian, a
/// one-hour delay, and 1,000 test tokens.
pub fn setup_with(delay: u64) -> Setup {
    start_cheat_block_timestamp_global(T0);
    let tree = tree0();
    let class = account_class();
    let (account, _) = class.deploy(@ctor_args(root(@tree), guardian(), delay)).unwrap();
    let token = deploy_token();
    IMockTokenDispatcher { contract_address: token }.mint(account, 1000);
    Setup { account, tree, token, class }
}

pub fn setup() -> Setup {
    setup_with(DELAY)
}

pub fn leaf_acc(s: @Setup) -> ILeafAccountDispatcher {
    ILeafAccountDispatcher { contract_address: *s.account }
}
pub fn leaf_acc_safe(s: @Setup) -> ILeafAccountSafeDispatcher {
    ILeafAccountSafeDispatcher { contract_address: *s.account }
}
pub fn src6(s: @Setup) -> ISRC6Dispatcher {
    ISRC6Dispatcher { contract_address: *s.account }
}
pub fn token(s: @Setup) -> IMockTokenDispatcher {
    IMockTokenDispatcher { contract_address: *s.token }
}

pub fn transfer_call(token: ContractAddress, to: ContractAddress, amount: u256) -> Call {
    let mut cd: Array<felt252> = array![];
    to.serialize(ref cd);
    amount.serialize(ref cd);
    Call { to: token, selector: selector!("transfer"), calldata: cd.span() }
}

pub fn approve_call(token: ContractAddress, spender: ContractAddress, amount: u256) -> Call {
    let mut cd: Array<felt252> = array![];
    spender.serialize(ref cd);
    amount.serialize(ref cd);
    Call { to: token, selector: selector!("approve"), calldata: cd.span() }
}

pub fn self_call(account: ContractAddress, selector: felt252, calldata: Array<felt252>) -> Call {
    Call { to: account, selector, calldata: calldata.span() }
}

/// Run one transaction the way the protocol does: __validate__ then __execute__, from caller 0,
/// with the given transaction hash and signature. Returns the first error, if any.
#[feature("safe_dispatcher")]
pub fn send_raw(
    account: ContractAddress, tx_hash: felt252, signature: Span<felt252>, calls: Array<Call>,
) -> SyscallResult<Array<Span<felt252>>> {
    let a = ISRC6SafeDispatcher { contract_address: account };
    start_cheat_transaction_hash(account, tx_hash);
    start_cheat_signature(account, signature);
    let v = a.__validate__(calls.clone());
    // Caller 0 for the __execute__ entry only, so the account's calls to itself keep their real
    // caller.
    let r = match v {
        Result::Ok(_) => {
            cheat_caller_address(account, zero(), CheatSpan::TargetCalls(1));
            a.__execute__(calls)
        },
        Result::Err(e) => Result::Err(e),
    };
    stop_cheat_signature(account);
    stop_cheat_transaction_hash(account);
    r
}

/// Sign `tx_hash` with `leaf` of `tree` and send the transaction.
pub fn send(
    account: ContractAddress, tree: @TestTree, leaf: u32, tx_hash: felt252, calls: Array<Call>,
) -> SyscallResult<Array<Span<felt252>>> {
    send_raw(account, tx_hash, sign(tree, leaf, tx_hash).span(), calls)
}

pub fn first_error(r: SyscallResult<Array<Span<felt252>>>) -> felt252 {
    match r {
        Result::Ok(_) => 'no error',
        Result::Err(e) => *e.at(0),
    }
}
