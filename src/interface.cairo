use starknet::account::Call;
use starknet::{ClassHash, ContractAddress};

/// SNIP-6 (SRC6) interface id.
pub const ISRC6_ID: felt252 = 0x2ceccef7f994940b3962a6c67e0ba4fcd37df7d131417c604f91e03caecc1cd;
/// SNIP-5 (SRC5) interface id.
pub const ISRC5_ID: felt252 = 0x3f918d17e5ee77373b56385708f855659a07f75997f365cf87748628532a055;

/// What `__validate__` and `is_valid_signature` return for a valid signature.
pub const VALIDATED: felt252 = 'VALID';

/// The state of a queued batch.
pub const PENDING_NONE: u8 = 0;
pub const PENDING_QUEUED: u8 = 1;
pub const PENDING_EXECUTED: u8 = 2;
pub const PENDING_CANCELLED: u8 = 3;

#[derive(Copy, Drop, Serde, PartialEq, Debug)]
pub struct SignerInfo {
    pub root: felt252,
    pub pub_seed: felt252,
    pub height: u32,
    pub epoch: u32,
    /// The lowest transaction leaf that may still sign.
    pub next_leaf: u32,
    /// Transaction leaves are 0 .. tx_leaves - 1; the rest of the tree signs off-chain messages
    /// only.
    pub tx_leaves: u32,
}

#[derive(Copy, Drop, Serde, PartialEq, Debug)]
pub struct Pending {
    pub calls_hash: felt252,
    pub ready_at: u64,
    pub expires_at: u64,
    pub state: u8,
}

/// SNIP-6 account interface.
#[starknet::interface]
pub trait ISRC6<TState> {
    fn __execute__(ref self: TState, calls: Array<Call>) -> Array<Span<felt252>>;
    fn __validate__(ref self: TState, calls: Array<Call>) -> felt252;
    fn is_valid_signature(self: @TState, hash: felt252, signature: Array<felt252>) -> felt252;
}

#[starknet::interface]
pub trait ISRC5<TState> {
    fn supports_interface(self: @TState, interface_id: felt252) -> bool;
}

#[starknet::interface]
pub trait IDeclarer<TState> {
    fn __validate_declare__(ref self: TState, class_hash: felt252) -> felt252;
}

#[starknet::interface]
pub trait IDeployable<TState> {
    fn __validate_deploy__(
        ref self: TState,
        class_hash: felt252,
        contract_address_salt: felt252,
        root: felt252,
        height: u32,
        pub_seed: felt252,
        guardian: ContractAddress,
        delay: u64,
    ) -> felt252;
}

#[starknet::interface]
pub trait ILeafAccount<TState> {
    // Views
    fn signer_info(self: @TState) -> SignerInfo;
    /// Transaction leaves left in the current tree.
    fn leaves_left(self: @TState) -> u32;
    fn guardian(self: @TState) -> ContractAddress;
    fn delay(self: @TState) -> u64;
    /// (has a limit, limit). Transfers and approvals of `token` above the limit wait for the delay.
    fn limit(self: @TState, token: ContractAddress) -> (bool, u256);
    fn pending(self: @TState, id: u64) -> Pending;
    fn pending_count(self: @TState) -> u64;
    /// Whether this batch would be queued instead of executed now.
    fn needs_delay(self: @TState, calls: Array<Call>) -> bool;
    fn hash_calls(self: @TState, calls: Array<Call>) -> felt252;

    // Anyone, after the delay: run a queued batch with exactly the calls that were signed.
    fn execute_queued(ref self: TState, id: u64, calls: Array<Call>) -> Array<Span<felt252>>;
    // The account itself or the guardian.
    fn cancel(ref self: TState, id: u64);

    // The account itself only, and only through the delay when one is set.
    fn set_guardian(ref self: TState, guardian: ContractAddress);
    fn set_delay(ref self: TState, delay: u64);
    fn set_limit(ref self: TState, token: ContractAddress, amount: u256);
    fn remove_limit(ref self: TState, token: ContractAddress);
    /// Install a new tree (epoch + 1). Use it when leaves run out, or with a new seed if the old
    /// one may be known.
    fn rotate_signer(ref self: TState, root: felt252, height: u32, pub_seed: felt252);
    fn upgrade(ref self: TState, new_class_hash: ClassHash);
}

/// Turning an existing account into a leaf account in place: after an upgrade to this class, the
/// account calls one of these on itself in the same transaction. Both refuse once a signer is set.
#[starknet::interface]
pub trait ILeafInit<TState> {
    fn initialize_leaf(
        ref self: TState,
        root: felt252,
        height: u32,
        pub_seed: felt252,
        guardian: ContractAddress,
        delay: u64,
    );
    /// The hook an upgrading account calls on its new class (data = [root, height, pub_seed,
    /// guardian, delay]).
    fn execute_after_upgrade(ref self: TState, data: Array<felt252>) -> Array<felt252>;
}
