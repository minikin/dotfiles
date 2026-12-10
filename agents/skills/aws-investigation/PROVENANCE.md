# aws-investigation provenance

source: ~/.agents/skills (AWS agent skills, installed by the AWS CLI skills installer)
path: aws-investigation
package: aws-investigation
version: v1
tree-sha256: 520b9884773a29d61639c15e85f271662cc29b9761fb49e992309017278ad8f4

Copied 2026-12-10. The installer records no git commit, so the version comes from its `.aws-skill-metadata`, which is not copied. The tree hash is the output of `find . -type f ! -name PROVENANCE.md -print0 | LC_ALL=C sort -z | xargs -0 shasum -a 256 | shasum -a 256` run inside this folder, and the files are byte-for-byte copies.
