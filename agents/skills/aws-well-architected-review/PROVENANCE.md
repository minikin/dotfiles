# aws-well-architected-review provenance

source: ~/.agents/skills (AWS agent skills, installed by the AWS CLI skills installer)
path: aws-well-architected-review
package: aws-well-architected-review
version: v5
tree-sha256: 11f29681d61fe1bae778852a2f270682a3ca95fefe90f1c1e2b1b759d0a5d157

Copied 2026-12-10. The installer records no git commit, so the version comes from its `.aws-skill-metadata`, which is not copied. The tree hash is the output of `find . -type f ! -name PROVENANCE.md -print0 | LC_ALL=C sort -z | xargs -0 shasum -a 256 | shasum -a 256` run inside this folder, and the files are byte-for-byte copies.
