# Infra stack

Load this when the change touches Terraform, Helm charts, Kubernetes manifests or CI workflow
files in the `infra` stack.

## Skills

- `terraform-skill`: module structure, state, providers, testing strategy.
- `terraform-style-guide`: naming, file layout, variables and outputs.
- `terraform-test`: native `terraform test` files and mocks.
- `refactor-module`: moving resources between modules with `moved` blocks instead of
  destroy and create.
- `kubernetes-skill`: workload specs, probes, resources, security context, network policy.
- `helm-gitops`: chart layout, values per environment, and the GitOps promotion flow.
- GitHub Actions hardening, when the diff touches workflows: pin actions by commit SHA, set
  `permissions` per job to the minimum, never interpolate untrusted event fields into `run`.

Load the write-mode skills in step 1. The step 3 reviewer loads the same skills and reviews the
diff against them.

## What replaces CRAP and mutation testing

Infra code has no unit coverage to score and no mutants worth running. Set `crap` and `mutants`
to `null` in the config. The evidence is the plan and the policy checks instead:

- Every `fast_gates` command for the stack passes through `shipwright run fast`.
- The plan for each affected root module or environment is reviewed. List every resource that is
  replaced or destroyed and say why. An unexplained replacement is a P1.
- The security scanner reports no new high or critical finding. A suppression needs a reason
  inline and owner approval.

Record the plan review in the `style` note, for example
`plan: 3 to add, 1 to change, 0 to destroy, reviewed`. The panel's security reviewer also checks
IAM and network changes.

## Recipes for the config

The CLI has no implicit defaults. Copy these into the `infra` stack of `.agents/shipwright.json`
and adapt them. `crap` and `mutants` must be set to `null` explicitly. Run Terraform commands per
root module, with `-chdir=<dir>` or a loop over the roots.

- `format`: `terraform fmt {file}` for `.tf` and `.tfvars`. Charts and YAML have no formatter by
  default.
- `fast_gates`:
  - `terraform fmt -check -recursive`
  - `terraform validate` (after `terraform init -backend=false`)
  - `tflint --recursive`
  - `trivy config .` or `checkov -d .`
  - `terraform test`
  - `helm lint <chart>`
  - `helm template <chart> -f <values> | kubeconform -strict -summary -ignore-missing-schemas`
  - `actionlint` and `zizmor .github/workflows` when workflows exist
- `crap`: `null`
- `mutants`: `null`

`fast_gates` must finish within the hook timeout of the slowest client, 30 seconds for Codex.
`terraform init` with providers to download and a slow `terraform test` suite rarely fit. Keep
them in CI or in a separate recipe and report their results in the hand-off.

`terraform plan` needs real credentials and state. Agents run it only against environments the
owner allows, never against production, and never `apply`. When no plan is allowed, say so in the
report and list the changes the plan would show from reading the code.

## Rules

- Helm `values` per environment change only through the GitOps flow the project documents.
  Never edit a rendered or generated manifest.
- Renaming a resource or moving it between modules needs a `moved` block. A destroy and create of
  stateful resources (databases, volumes, buckets) goes to the owner.
- Secrets never appear in Terraform variables defaults, values files or rendered manifests.
  Reference the secret manager.
