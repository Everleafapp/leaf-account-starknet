pub mod account;
pub mod interface;
pub mod wots;
/// Test-only contracts (a token and a classical account). Not for deployment.
pub mod mocks {
    pub mod classic_account;
    pub mod token;
}
