# CI

`github-actions.yml` is the GitHub Actions workflow for this repository: the Cairo build and all snforge tests, and
the signer's build and tests on Node 22 and 24, plus a check that `tests/test_vectors.cairo` matches what the
TypeScript signer produces.

It is kept here rather than in `.github/workflows/` so it can be reviewed before it runs. To enable it:

```sh
mkdir -p .github/workflows && git mv ci/github-actions.yml .github/workflows/ci.yml
```

Locally, the same checks are:

```sh
scarb build && snforge test
cd signer && npm ci && npm run build && npm test
npm run vectors && cd .. && scarb fmt && git diff --exit-code -- tests/test_vectors.cairo
```
