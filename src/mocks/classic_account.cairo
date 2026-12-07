//! Test only: a classical account signed with one STARK-curve key, standing in for an existing
//! (exposed) account that upgrades itself into a leaf account. Not for deployment.

#[starknet::interface]
pub trait IClassicAccount<TState> {
    fn __execute__(ref self: TState, calls: Array<starknet::account::Call>) -> Array<Span<felt252>>;
    fn __validate__(ref self: TState, calls: Array<starknet::account::Call>) -> felt252;
    fn get_public_key(self: @TState) -> felt252;
    fn upgrade(ref self: TState, new_class_hash: starknet::ClassHash);
    /// Argent 0.4-style upgrade: library-call `perform_upgrade(new_class_hash, data)` on the new
    /// class, which replaces the class and migrates.
    fn upgrade_with_data(
        ref self: TState, new_class_hash: starknet::ClassHash, data: Array<felt252>,
    );
}

#[starknet::contract(account)]
pub mod ClassicAccount {
    use core::ecdsa::check_ecdsa_signature;
    use core::num::traits::Zero;
    use starknet::account::Call;
    use starknet::storage::{StoragePointerReadAccess, StoragePointerWriteAccess};
    use starknet::syscalls::{call_contract_syscall, library_call_syscall, replace_class_syscall};
    use starknet::{
        ClassHash, SyscallResultTrait, get_caller_address, get_contract_address, get_tx_info,
    };

    #[storage]
    struct Storage {
        public_key: felt252,
    }

    #[constructor]
    fn constructor(ref self: ContractState, public_key: felt252) {
        self.public_key.write(public_key);
    }

    #[abi(embed_v0)]
    impl ClassicAccountImpl of super::IClassicAccount<ContractState> {
        fn __execute__(ref self: ContractState, calls: Array<Call>) -> Array<Span<felt252>> {
            assert(get_caller_address().is_zero(), 'invalid caller');
            let mut res: Array<Span<felt252>> = array![];
            for call in calls.span() {
                res
                    .append(
                        call_contract_syscall(*call.to, *call.selector, *call.calldata)
                            .unwrap_syscall(),
                    );
            }
            res
        }

        fn __validate__(ref self: ContractState, calls: Array<Call>) -> felt252 {
            let info = get_tx_info().unbox();
            let sig = info.signature;
            assert(sig.len() == 2, 'bad signature length');
            assert(
                check_ecdsa_signature(
                    info.transaction_hash, self.public_key.read(), *sig.at(0), *sig.at(1),
                ),
                'invalid signature',
            );
            'VALID'
        }

        fn get_public_key(self: @ContractState) -> felt252 {
            self.public_key.read()
        }

        fn upgrade(ref self: ContractState, new_class_hash: ClassHash) {
            assert(get_caller_address() == get_contract_address(), 'only self');
            replace_class_syscall(new_class_hash).unwrap_syscall();
        }

        fn upgrade_with_data(
            ref self: ContractState, new_class_hash: ClassHash, data: Array<felt252>,
        ) {
            assert(get_caller_address() == get_contract_address(), 'only self');
            let mut cd: Array<felt252> = array![new_class_hash.into()];
            data.serialize(ref cd);
            library_call_syscall(new_class_hash, selector!("perform_upgrade"), cd.span())
                .unwrap_syscall();
        }
    }
}
