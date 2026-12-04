---
name: helm-gitops
description: Write or review Helm charts, Argo CD GitOps workflows, or Terraform changes to Amazon EKS clusters and add-ons.
---

# Helm, GitOps and EKS

Use the `kubernetes-skill` failure-mode workflow when available. Record the
target environments, Kubernetes versions, and deployment owner. Load only
the references that match the diff.

- For charts, values, dependencies, or chart tests, read [Helm](references/helm.md).
- For Argo CD bootstrapping, drift, sync ordering, or promotion, read [Argo CD](references/argo-cd.md).
- For Terraform EKS infrastructure, read [EKS](references/eks.md).

In write mode, review the current configuration, edit the owning source,
and run the relevant local checks. Report the exact commands, outcomes,
and evidence still needed for rollout.

In review mode, trace the diff through the rendered manifests, reconciliation,
or Terraform plan as applicable. Report findings by severity with file and line,
failure condition, impact, and a concrete fix. Record validation gaps separately.

- **P1** is a defect such as an invalid manifest, a proven access exposure, or a destructive plan outside the approved scope.
- **P2** is a concrete risk worth fixing before shipping, such as missing evidence for dependency integrity or a likely failed rollback.
- **nit** is an optional improvement.

Use Git as the source of truth. Never run `kubectl apply` against a
GitOps-managed cluster, including server dry runs. Get explicit human approval
for destructive infrastructure commands. Leave pushes to the owner. If the
owner authorizes a commit, use configured signing and omit attribution trailers.
