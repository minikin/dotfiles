# aws-ai-ml provenance

source: ~/.agents/skills (AWS agent skills, installed by the AWS CLI skills installer)
path: aws-ai-ml
package: aws-ai-ml
version: v9
tree-sha256: c639eb4c1691add7ff3b2ca94a580a463f0e11c9302d3debeb56cd880bb7a40e

Copied 2026-12-10. The installer records no git commit, so the version comes from its `.aws-skill-metadata`, which is not copied. The tree hash is the output of `find . -type f ! -name PROVENANCE.md -print0 | LC_ALL=C sort -z | xargs -0 shasum -a 256 | shasum -a 256` run inside this folder, and the files are byte-for-byte copies.
