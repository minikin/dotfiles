# Local policy

This repository adds this policy to the upstream skill. It applies to the
entrypoint, references, and commands copied from examples.

Get explicit owner approval for the exact operation and target before a
command changes real infrastructure or shared state. This includes Terraform
apply, destroy, import, state mv, state rm, force-unlock, backend migration,
and live Terraform tests that create or destroy resources. It also includes
Kubernetes apply, delete, rollout undo, any other write to a cluster, and
Helm install, upgrade, uninstall, or test against a cluster. For applications
managed by GitOps, change the source and let the approved reconciler apply it.
Never run `kubectl apply` against a GitOps-managed cluster.

Read-only and local checks can run without separate approval. Examples include
Terraform fmt, validate, tflint, saving a plan locally, and Terraform tests
whose providers are all mocked. Check that planning and test fixtures have
no side-effecting programs or live providers before running them. Helm lint,
helm template, kubeconform, and kubectl diff using a read-only context also
qualify. Use an authorized context and keep credentials, state and saved
plans out of logs and commits.

Use tools from the project's pinned toolchain, such as mise, uv, or repository
lockfiles. Obtain explicit owner approval before installing missing tools.
Do not pipe downloads into a shell or use unpinned installers. Get explicit
owner approval before sending project data to any external service.

Agents never push. Use configured signing for approved commits and omit
attribution trailers.
