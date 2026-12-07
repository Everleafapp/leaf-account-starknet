pub mod wots;
pub mod interface;
pub mod account;
/// Test-only contracts (a token and a classical account). Not for deployment.
pub mod mocks {
    pub mod classic_account;
    pub mod token;
}
