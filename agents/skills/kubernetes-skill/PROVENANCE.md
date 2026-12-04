# kubernetes-skill provenance

- [Upstream repository](https://github.com/lukasniessen/kubernetes-skill)
- Default branch `main` at `34f93c1e409156958cc7c410ab1aa88ab512f10f`
- Fetched 2026-12-03
- License `MIT`

## Files kept

- The root `LICENSE` is a byte-for-byte copy. Upstream has no `NOTICE`.
- `SKILL.md`
- `references/api-drift.md`
- `references/conditional/aks-patterns.md`
- `references/conditional/eks-patterns.md`
- `references/conditional/gitops-controllers.md`
- `references/conditional/gke-patterns.md`
- `references/conditional/observability-stacks.md`
- `references/conditional/openshift-patterns.md`
- `references/daemonset-operator-patterns.md`
- `references/deployment-patterns.md`
- `references/do-dont-patterns.md`
- `references/examples-bad.md`
- `references/examples-good.md`
- `references/fragile-rollouts.md`
- `references/helm-patterns.md`
- `references/insecure-workload-defaults.md`
- `references/job-patterns.md`
- `references/kustomize-patterns.md`
- `references/multi-tenancy.md`
- `references/network-exposure.md`
- `references/observability.md`
- `references/privilege-sprawl.md`
- `references/resource-starvation.md`
- `references/security-hardening.md`
- `references/stateful-patterns.md`
- `references/storage-and-state.md`
- `references/validation-and-policy.md`

## Files dropped

- The documentation site, marketing image, upstream CI, marketplace metadata, and repository documentation are omitted.

## Local changes

- `SKILL.md` adds a pointer to the local policy immediately after the upstream frontmatter. Existing license notices are preserved.
- `LOCAL-POLICY.md` records this repository's approval and toolchain rules.
- `references/validation-and-policy.md` leaves tool provisioning to the pinned toolchain in the CI example.
- `references/examples-bad.md` uses a reserved email domain and credential placeholders.
