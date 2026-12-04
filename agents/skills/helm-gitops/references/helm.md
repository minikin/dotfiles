# Helm chart review

- Compare `values.schema.json` with defaults, supported overrides, and the values consumed by changed templates. Check required keys, types, bounds, and nested objects. Exercise valid values and invalid values for any contract that changes. Helm validates the merged values, including subchart constraints. [Helm charts and schema files](https://helm.sh/docs/topics/charts/#schema-files)
- Check `Chart.yaml`, `Chart.lock`, and vendored `charts/` together. Match each archive's name and version to the lock. Verify its SHA-256 against a trusted per-artifact digest or verify its signed provenance with the project's trusted key. The lock digest covers dependency metadata. It does not authenticate archive bytes. For unpacked subcharts, verify the original archive and compare the extracted tree. Keep review offline and report dependencies whose bytes cannot be verified. [Helm chart dependencies](https://helm.sh/docs/topics/charts/#chart-dependencies) and [Helm provenance and integrity](https://helm.sh/docs/topics/provenance/)
- Lint and render with each affected environment's values in deployment order. Match release name, namespace, Kubernetes version, and additional API capabilities supplied by the reconciler. The example is Bash and uses local versioned JSON schemas for native and custom resources. Set the variables and schema path templates to match the project.

```bash
set -o pipefail
helm lint "$chart" --strict --kube-version "$kube_version" -f "$values" &&
helm template "$release" "$chart" --namespace "$namespace" \
  --kube-version "$kube_version" --include-crds -f "$values" |
  kubeconform -strict -summary -kubernetes-version "$kube_version" \
    -schema-location "$native_schema_path_template" \
    -schema-location "$custom_schema_path_template"
```

Stop on a failed lint. Treat missing schemas as a validation gap to resolve
with schemas for the deployed APIs. Inspect the output for selector and port
alignment, permissions, upgrade behavior, and CRD ownership. Schema
validation cannot reproduce the cluster's admission checks.
[Helm lint](https://helm.sh/docs/helm/helm_lint/),
[Helm template](https://helm.sh/docs/helm/helm_template/), and
[kubeconform schema locations](https://github.com/yannh/kubeconform#overriding-schemas-location)

Review hooks annotated with `helm.sh/hook: test`. Check that they exercise a
user-visible outcome, fail on errors, and have bounded execution and cleanup.
Run `helm test` only against an authorized disposable Helm release. For an
Argo CD-managed chart, check its hook mapping and use the project's disposable
test workflow. Argo CD renders with Helm and manages the application lifecycle.
[Helm chart tests](https://helm.sh/docs/topics/chart_tests/) and
[Argo CD Helm integration](https://argo-cd.readthedocs.io/en/stable/user-guide/helm/)
