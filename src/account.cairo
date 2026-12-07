//! LeafAccount: a Starknet account (SNIP-6) whose signer is a Merkle tree of WOTS+ one-time keys
//! over Poseidon.
//!
//! - Each transaction is signed by one leaf of the tree. The account records the lowest leaf that
//! may still sign
//!   and refuses any leaf below it, so a one-time key never verifies twice (skipping forward is
//!   allowed).
//! - The top sixteenth of the tree signs off-chain messages only (`is_valid_signature`) and never
//! transactions.
//! - With a delay set, a batch that changes the account's own settings, or moves more than a
//! token's limit, is
//!   queued instead of executed. Anyone can run it after the delay; the account or its guardian can
//!   cancel it.
//! - An existing account can become a leaf account in place: upgrade to this class and call
//! `initialize_leaf`
//!   (or the `execute_after_upgrade` hook) in the same transaction.
//!
//! - SNIP-9 v2 outside execution (`execute_from_outside_v2`): a relayer or paymaster submits a
//! batch the account signed with a transaction leaf over the SNIP-12 hash; the leaf is burned and
//! the
//!   delay rules apply as for `__execute__`.
//!
//! Signature layout: [leaf, sig_0 .. sig_65, path_0 .. path_(h-1)].

#[starknet::contract(account)]
pub mod LeafAccount {
    use core::hash::{HashStateExTrait, HashStateTrait};
    use core::num::traits::Zero;
    use core::poseidon::{PoseidonTrait, poseidon_hash_span};
    use starknet::account::Call;
    use starknet::storage::{
        Map, StorageMapReadAccess, StorageMapWriteAccess, StoragePointerReadAccess,
        StoragePointerWriteAccess,
    };
    use starknet::syscalls::{call_contract_syscall, replace_class_syscall};
    use starknet::{
        ClassHash, ContractAddress, SyscallResultTrait, get_block_timestamp, get_caller_address,
        get_contract_address, get_tx_info,
    };
    use crate::interface::{
        ANY_CALLER, IDeclarer, IDeployable, ILeafAccount, ILeafInit, IOutsideHash, ISRC5, ISRC5_ID,
        ISRC6, ISRC6_ID, ISRC9_V2, ISRC9_V2_ID, OutsideExecution, PENDING_CANCELLED,
        PENDING_EXECUTED, PENDING_NONE, PENDING_QUEUED, Pending, SignerInfo, VALIDATED,
    };
    use crate::wots::{LEN, MAX_EPOCH, MAX_HEIGHT, MIN_HEIGHT, pow2, valid_pub_seed, verify};

    /// The longest delay an account can set: 30 days.
    pub const MAX_DELAY: u64 = 2592000;
    /// A queued batch can run for 7 days after it is ready, then it expires.
    pub const EXECUTION_WINDOW: u64 = 604800;

    // Storage names carry a `leaf_` prefix so they cannot collide with an upgraded account's old
    // storage.
    #[storage]
    struct Storage {
        leaf_root: felt252,
        leaf_pub_seed: felt252,
        leaf_height: u32,
        leaf_epoch: u32,
        leaf_next: u32,
        leaf_guardian: ContractAddress,
        leaf_delay: u64,
        leaf_has_limit: Map<ContractAddress, bool>,
        leaf_limit: Map<ContractAddress, u256>,
        leaf_pending_hash: Map<u64, felt252>,
        leaf_pending_ready: Map<u64, u64>,
        leaf_pending_state: Map<u64, u8>,
        leaf_pending_count: u64,
        leaf_outside_nonce: Map<felt252, bool>,
    }

    #[event]
    #[derive(Drop, starknet::Event)]
    pub enum Event {
        SignerSet: SignerSet,
        GuardianSet: GuardianSet,
        DelaySet: DelaySet,
        LimitSet: LimitSet,
        Queued: Queued,
        Executed: Executed,
        Cancelled: Cancelled,
        Upgraded: Upgraded,
    }

    #[derive(Drop, starknet::Event)]
    pub struct SignerSet {
        pub root: felt252,
        pub height: u32,
        pub pub_seed: felt252,
        pub epoch: u32,
    }
    #[derive(Drop, starknet::Event)]
    pub struct GuardianSet {
        pub guardian: ContractAddress,
    }
    #[derive(Drop, starknet::Event)]
    pub struct DelaySet {
        pub delay: u64,
    }
    #[derive(Drop, starknet::Event)]
    pub struct LimitSet {
        #[key]
        pub token: ContractAddress,
        pub has_limit: bool,
        pub amount: u256,
    }
    #[derive(Drop, starknet::Event)]
    pub struct Queued {
        #[key]
        pub id: u64,
        pub calls_hash: felt252,
        pub ready_at: u64,
        pub calls: Span<Call>,
    }
    #[derive(Drop, starknet::Event)]
    pub struct Executed {
        #[key]
        pub id: u64,
    }
    #[derive(Drop, starknet::Event)]
    pub struct Cancelled {
        #[key]
        pub id: u64,
        pub by: ContractAddress,
    }
    #[derive(Drop, starknet::Event)]
    pub struct Upgraded {
        pub class_hash: ClassHash,
    }

    #[constructor]
    fn constructor(
        ref self: ContractState,
        root: felt252,
        height: u32,
        pub_seed: felt252,
        guardian: ContractAddress,
        delay: u64,
    ) {
        self._init(root, height, pub_seed, guardian, delay);
    }

    #[abi(embed_v0)]
    impl SRC6Impl of ISRC6<ContractState> {
        fn __execute__(ref self: ContractState, calls: Array<Call>) -> Array<Span<felt252>> {
            assert(get_caller_address().is_zero(), 'Leaf: invalid caller');
            if self._needs_delay(calls.span()) {
                self._queue(calls.span());
                return array![];
            }
            execute_calls(calls.span())
        }

        fn __validate__(ref self: ContractState, calls: Array<Call>) -> felt252 {
            self._validate_tx()
        }

        fn is_valid_signature(
            self: @ContractState, hash: felt252, signature: Array<felt252>,
        ) -> felt252 {
            let sig = signature.span();
            let height = self.leaf_height.read();
            if sig.len() != 1 + LEN + height {
                return 0;
            }
            let leaf: u32 = match (*sig.at(0)).try_into() {
                Option::Some(v) => v,
                Option::None => { return 0; },
            };
            // Off-chain messages use the message region only, so they can never spend a transaction
            // leaf.
            if leaf < tx_leaves(height) || leaf >= pow2(height) {
                return 0;
            }
            if verify(
                sig.slice(1, LEN),
                hash,
                leaf,
                sig.slice(1 + LEN, height),
                self.leaf_root.read(),
                self.leaf_pub_seed.read(),
                self.leaf_epoch.read(),
            ) {
                VALIDATED
            } else {
                0
            }
        }
    }

    #[abi(embed_v0)]
    impl SRC5Impl of ISRC5<ContractState> {
        fn supports_interface(self: @ContractState, interface_id: felt252) -> bool {
            interface_id == ISRC6_ID || interface_id == ISRC5_ID || interface_id == ISRC9_V2_ID
        }
    }

    #[abi(embed_v0)]
    impl SRC9Impl of ISRC9_V2<ContractState> {
        fn execute_from_outside_v2(
            ref self: ContractState, outside_execution: OutsideExecution, signature: Span<felt252>,
        ) -> Array<Span<felt252>> {
            let oe = outside_execution;
            let caller: felt252 = oe.caller.into();
            if caller != ANY_CALLER {
                assert(get_caller_address() == oe.caller, 'Leaf: invalid outside caller');
            }
            let now = get_block_timestamp();
            assert(oe.execute_after < now, 'Leaf: now <= execute_after');
            assert(now < oe.execute_before, 'Leaf: now >= execute_before');
            assert(!self.leaf_outside_nonce.read(oe.nonce), 'Leaf: duplicated nonce');
            self.leaf_outside_nonce.write(oe.nonce, true);
            let hash = outside_hash(@oe, get_contract_address(), get_tx_info().unbox().chain_id);
            self._check_and_burn(signature, hash);
            if self._needs_delay(oe.calls) {
                self._queue(oe.calls);
                return array![];
            }
            execute_calls(oe.calls)
        }

        fn is_valid_outside_execution_nonce(self: @ContractState, nonce: felt252) -> bool {
            !self.leaf_outside_nonce.read(nonce)
        }
    }

    #[abi(embed_v0)]
    impl OutsideHashImpl of IOutsideHash<ContractState> {
        fn outside_execution_hash(
            self: @ContractState, outside_execution: OutsideExecution,
        ) -> felt252 {
            outside_hash(@outside_execution, get_contract_address(), get_tx_info().unbox().chain_id)
        }
    }

    #[abi(embed_v0)]
    impl DeclarerImpl of IDeclarer<ContractState> {
        fn __validate_declare__(ref self: ContractState, class_hash: felt252) -> felt252 {
            self._validate_tx()
        }
    }

    #[abi(embed_v0)]
    impl DeployableImpl of IDeployable<ContractState> {
        fn __validate_deploy__(
            ref self: ContractState,
            class_hash: felt252,
            contract_address_salt: felt252,
            root: felt252,
            height: u32,
            pub_seed: felt252,
            guardian: ContractAddress,
            delay: u64,
        ) -> felt252 {
            self._validate_tx()
        }
    }

    #[abi(embed_v0)]
    impl LeafAccountImpl of ILeafAccount<ContractState> {
        fn signer_info(self: @ContractState) -> SignerInfo {
            let height = self.leaf_height.read();
            SignerInfo {
                root: self.leaf_root.read(),
                pub_seed: self.leaf_pub_seed.read(),
                height,
                epoch: self.leaf_epoch.read(),
                next_leaf: self.leaf_next.read(),
                tx_leaves: tx_leaves(height),
            }
        }

        fn leaves_left(self: @ContractState) -> u32 {
            let total = tx_leaves(self.leaf_height.read());
            let next = self.leaf_next.read();
            if next >= total {
                0
            } else {
                total - next
            }
        }

        fn guardian(self: @ContractState) -> ContractAddress {
            self.leaf_guardian.read()
        }

        fn delay(self: @ContractState) -> u64 {
            self.leaf_delay.read()
        }

        fn limit(self: @ContractState, token: ContractAddress) -> (bool, u256) {
            (self.leaf_has_limit.read(token), self.leaf_limit.read(token))
        }

        fn pending(self: @ContractState, id: u64) -> Pending {
            let ready_at = self.leaf_pending_ready.read(id);
            Pending {
                calls_hash: self.leaf_pending_hash.read(id),
                ready_at,
                expires_at: if ready_at == 0 {
                    0
                } else {
                    ready_at + EXECUTION_WINDOW
                },
                state: self.leaf_pending_state.read(id),
            }
        }

        fn pending_count(self: @ContractState) -> u64 {
            self.leaf_pending_count.read()
        }

        fn needs_delay(self: @ContractState, calls: Array<Call>) -> bool {
            self._needs_delay(calls.span())
        }

        fn hash_calls(self: @ContractState, calls: Array<Call>) -> felt252 {
            hash_calls(calls.span())
        }

        fn execute_queued(
            ref self: ContractState, id: u64, calls: Array<Call>,
        ) -> Array<Span<felt252>> {
            assert(self.leaf_pending_state.read(id) == PENDING_QUEUED, 'Leaf: not queued');
            let ready_at = self.leaf_pending_ready.read(id);
            let now = get_block_timestamp();
            assert(now >= ready_at, 'Leaf: delay not over');
            assert(now < ready_at + EXECUTION_WINDOW, 'Leaf: expired');
            assert(
                hash_calls(calls.span()) == self.leaf_pending_hash.read(id), 'Leaf: calls differ',
            );
            self.leaf_pending_state.write(id, PENDING_EXECUTED);
            self.emit(Executed { id });
            execute_calls(calls.span())
        }

        fn cancel(ref self: ContractState, id: u64) {
            let caller = get_caller_address();
            let guardian = self.leaf_guardian.read();
            assert(
                caller == get_contract_address() || (guardian.is_non_zero() && caller == guardian),
                'Leaf: only account or guardian',
            );
            assert(self.leaf_pending_state.read(id) == PENDING_QUEUED, 'Leaf: not queued');
            self.leaf_pending_state.write(id, PENDING_CANCELLED);
            self.emit(Cancelled { id, by: caller });
        }

        fn set_guardian(ref self: ContractState, guardian: ContractAddress) {
            self._only_self();
            assert(guardian != get_contract_address(), 'Leaf: guardian is self');
            self.leaf_guardian.write(guardian);
            self.emit(GuardianSet { guardian });
        }

        fn set_delay(ref self: ContractState, delay: u64) {
            self._only_self();
            assert(delay <= MAX_DELAY, 'Leaf: delay too long');
            self.leaf_delay.write(delay);
            self.emit(DelaySet { delay });
        }

        fn set_limit(ref self: ContractState, token: ContractAddress, amount: u256) {
            self._only_self();
            self.leaf_has_limit.write(token, true);
            self.leaf_limit.write(token, amount);
            self.emit(LimitSet { token, has_limit: true, amount });
        }

        fn remove_limit(ref self: ContractState, token: ContractAddress) {
            self._only_self();
            self.leaf_has_limit.write(token, false);
            self.leaf_limit.write(token, 0);
            self.emit(LimitSet { token, has_limit: false, amount: 0 });
        }

        fn rotate_signer(ref self: ContractState, root: felt252, height: u32, pub_seed: felt252) {
            self._only_self();
            self._set_signer(root, height, pub_seed, self.leaf_epoch.read() + 1);
        }

        fn upgrade(ref self: ContractState, new_class_hash: ClassHash) {
            self._only_self();
            assert(new_class_hash.is_non_zero(), 'Leaf: zero class hash');
            replace_class_syscall(new_class_hash).unwrap_syscall();
            self.emit(Upgraded { class_hash: new_class_hash });
        }
    }

    #[abi(embed_v0)]
    impl LeafInitImpl of ILeafInit<ContractState> {
        fn initialize_leaf(
            ref self: ContractState,
            root: felt252,
            height: u32,
            pub_seed: felt252,
            guardian: ContractAddress,
            delay: u64,
        ) {
            self._only_self();
            self._init(root, height, pub_seed, guardian, delay);
        }

        fn execute_after_upgrade(ref self: ContractState, data: Array<felt252>) -> Array<felt252> {
            self._only_self();
            self._init_from(data.span());
            array![]
        }

        fn perform_upgrade(
            ref self: ContractState, new_implementation: ClassHash, data: Span<felt252>,
        ) {
            self._only_self();
            assert(new_implementation.is_non_zero(), 'Leaf: zero class hash');
            replace_class_syscall(new_implementation).unwrap_syscall();
            self.emit(Upgraded { class_hash: new_implementation });
            if data.len() != 0 {
                self._init_from(data);
            }
        }
    }

    #[generate_trait]
    impl InternalImpl of InternalTrait {
        fn _init(
            ref self: ContractState,
            root: felt252,
            height: u32,
            pub_seed: felt252,
            guardian: ContractAddress,
            delay: u64,
        ) {
            assert(self.leaf_root.read().is_zero(), 'Leaf: already initialized');
            assert(delay <= MAX_DELAY, 'Leaf: delay too long');
            self._set_signer(root, height, pub_seed, 0);
            self.leaf_guardian.write(guardian);
            self.leaf_delay.write(delay);
            if guardian.is_non_zero() {
                self.emit(GuardianSet { guardian });
            }
            self.emit(DelaySet { delay });
        }

        /// Initialise from [root, height, pub_seed, guardian, delay].
        fn _init_from(ref self: ContractState, d: Span<felt252>) {
            assert(d.len() == 5, 'Leaf: bad init data');
            let height: u32 = (*d.at(1)).try_into().expect('Leaf: bad height');
            let guardian: ContractAddress = (*d.at(3)).try_into().expect('Leaf: bad guardian');
            let delay: u64 = (*d.at(4)).try_into().expect('Leaf: bad delay');
            self._init(*d.at(0), height, *d.at(2), guardian, delay);
        }

        fn _set_signer(
            ref self: ContractState, root: felt252, height: u32, pub_seed: felt252, epoch: u32,
        ) {
            assert(root.is_non_zero(), 'Leaf: zero root');
            assert(height >= MIN_HEIGHT && height <= MAX_HEIGHT, 'Leaf: bad height');
            assert(valid_pub_seed(pub_seed), 'Leaf: bad public seed');
            assert(epoch <= MAX_EPOCH, 'Leaf: no epochs left');
            self.leaf_root.write(root);
            self.leaf_height.write(height);
            self.leaf_pub_seed.write(pub_seed);
            self.leaf_epoch.write(epoch);
            self.leaf_next.write(0);
            self.emit(SignerSet { root, height, pub_seed, epoch });
        }

        fn _only_self(self: @ContractState) {
            assert(get_caller_address() == get_contract_address(), 'Leaf: only the account');
        }

        /// Check the transaction signature and burn its leaf (and every unused leaf below it).
        fn _validate_tx(ref self: ContractState) -> felt252 {
            let info = get_tx_info().unbox();
            self._check_and_burn(info.signature, info.transaction_hash);
            VALIDATED
        }

        /// Check a transaction-leaf signature over `hash` and burn the leaf (and every unused leaf
        /// below it). Used by transactions and by outside executions alike.
        fn _check_and_burn(ref self: ContractState, sig: Span<felt252>, hash: felt252) {
            let height = self.leaf_height.read();
            assert(sig.len() == 1 + LEN + height, 'Leaf: bad signature length');
            let leaf: u32 = (*sig.at(0)).try_into().expect('Leaf: bad leaf');
            assert(leaf >= self.leaf_next.read(), 'Leaf: leaf used');
            assert(leaf < tx_leaves(height), 'Leaf: not a transaction leaf');
            assert(
                verify(
                    sig.slice(1, LEN),
                    hash,
                    leaf,
                    sig.slice(1 + LEN, height),
                    self.leaf_root.read(),
                    self.leaf_pub_seed.read(),
                    self.leaf_epoch.read(),
                ),
                'Leaf: invalid signature',
            );
            self.leaf_next.write(leaf + 1);
        }

        fn _needs_delay(self: @ContractState, calls: Span<Call>) -> bool {
            if self.leaf_delay.read() == 0 {
                return false;
            }
            let this = get_contract_address();
            for call in calls {
                if *call.to == this {
                    let s = *call.selector;
                    if s != selector!("cancel") && s != selector!("execute_queued") {
                        return true;
                    }
                } else if self._over_limit(*call.to, *call.selector, *call.calldata) {
                    return true;
                }
            }
            false
        }

        /// True if this call moves or approves more of `token` than its limit. Calldata that cannot
        /// be read as the standard ERC-20 arguments counts as over the limit.
        fn _over_limit(
            self: @ContractState,
            token: ContractAddress,
            selector: felt252,
            calldata: Span<felt252>,
        ) -> bool {
            if !self.leaf_has_limit.read(token) {
                return false;
            }
            let at: u32 = if selector == selector!("transfer")
                || selector == selector!("approve")
                || selector == selector!("increase_allowance")
                || selector == selector!("increaseAllowance") {
                1
            } else if selector == selector!("transfer_from")
                || selector == selector!("transferFrom") {
                2
            } else {
                return false;
            };
            if calldata.len() < at + 2 {
                return true;
            }
            let low: Option<u128> = (*calldata.at(at)).try_into();
            let high: Option<u128> = (*calldata.at(at + 1)).try_into();
            match (low, high) {
                (Option::Some(l), Option::Some(h)) => u256 { low: l, high: h } > self
                    .leaf_limit
                    .read(token),
                _ => true,
            }
        }

        fn _queue(ref self: ContractState, calls: Span<Call>) {
            let id = self.leaf_pending_count.read();
            let calls_hash = hash_calls(calls);
            let ready_at = get_block_timestamp() + self.leaf_delay.read();
            assert(self.leaf_pending_state.read(id) == PENDING_NONE, 'Leaf: id in use');
            self.leaf_pending_hash.write(id, calls_hash);
            self.leaf_pending_ready.write(id, ready_at);
            self.leaf_pending_state.write(id, PENDING_QUEUED);
            self.leaf_pending_count.write(id + 1);
            self.emit(Queued { id, calls_hash, ready_at, calls });
        }
    }

    /// Transaction leaves: the tree minus its top sixteenth, which signs off-chain messages only.
    pub fn tx_leaves(height: u32) -> u32 {
        if height < MIN_HEIGHT {
            return 0;
        }
        let total = pow2(height);
        total - total / 16
    }

    /// Poseidon over the serialized calls (to, selector, calldata length, calldata, for each call).
    pub fn hash_calls(calls: Span<Call>) -> felt252 {
        let mut data: Array<felt252> = array![];
        calls.serialize(ref data);
        poseidon_hash_span(data.span())
    }

    // SNIP-12 revision 1 type hashes (sn_keccak of the type strings in SNIP-9 v2 and SNIP-12).
    // "StarknetDomain"("name":"shortstring","version":"shortstring","chainId":"shortstring","revision":"shortstring")
    pub const STARKNET_DOMAIN_TYPE_HASH: felt252 =
        0x1ff2f602e42168014d405a94f75e8a93d640751d71d16311266e140d8b0a210;
    // "OutsideExecution"("Caller":"ContractAddress","Nonce":"felt","Execute After":"u128",
    // "Execute Before":"u128","Calls":"Call*")"Call"("To":"ContractAddress","Selector":"selector",
    // "Calldata":"felt*")
    pub const OUTSIDE_EXECUTION_TYPE_HASH: felt252 =
        0x312b56c05a7965066ddbda31c016d8d05afc305071c0ca3cdc2192c3c2f1f0f;
    // "Call"("To":"ContractAddress","Selector":"selector","Calldata":"felt*")
    pub const CALL_TYPE_HASH: felt252 =
        0x3635c7f2a7ba93844c0d064e18e487f35ab90f7c39d00f186a781fc3f0c2ca9;

    /// SNIP-12 (revision 1) message hash of an outside execution, domain
    /// { name: 'Account.execute_from_outside', version: 2, chainId, revision: 1 }.
    pub fn outside_hash(
        oe: @OutsideExecution, account: ContractAddress, chain_id: felt252,
    ) -> felt252 {
        let domain = PoseidonTrait::new()
            .update_with(STARKNET_DOMAIN_TYPE_HASH)
            .update_with('Account.execute_from_outside')
            .update_with(2)
            .update_with(chain_id)
            .update_with(1)
            .finalize();
        let mut hashed_calls: Array<felt252> = array![];
        for call in *oe.calls {
            hashed_calls
                .append(
                    PoseidonTrait::new()
                        .update_with(CALL_TYPE_HASH)
                        .update_with(*call.to)
                        .update_with(*call.selector)
                        .update_with(poseidon_hash_span(*call.calldata))
                        .finalize(),
                );
        }
        let message = PoseidonTrait::new()
            .update_with(OUTSIDE_EXECUTION_TYPE_HASH)
            .update_with(*oe.caller)
            .update_with(*oe.nonce)
            .update_with(*oe.execute_after)
            .update_with(*oe.execute_before)
            .update_with(poseidon_hash_span(hashed_calls.span()))
            .finalize();
        PoseidonTrait::new()
            .update_with('StarkNet Message')
            .update_with(domain)
            .update_with(account)
            .update_with(message)
            .finalize()
    }

    fn execute_calls(calls: Span<Call>) -> Array<Span<felt252>> {
        let mut res: Array<Span<felt252>> = array![];
        for call in calls {
            res
                .append(
                    call_contract_syscall(*call.to, *call.selector, *call.calldata)
                        .unwrap_syscall(),
                );
        }
        res
    }
}
