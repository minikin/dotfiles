# aws-billing-and-cost-management provenance

source: ~/.agents/skills (AWS agent skills, installed by the AWS CLI skills installer)
path: aws-billing-and-cost-management
package: aws-billing-and-cost-management
version: v2
tree-sha256: bfaa9b2438d4d91fcb6ebe5afdf06952c4eb4bd5e143b391c1302ab0422875e4

Copied 2026-12-10. The installer records no git commit, so the version comes from its `.aws-skill-metadata`, which is not copied. The tree hash is the output of `find . -type f ! -name PROVENANCE.md -print0 | LC_ALL=C sort -z | xargs -0 shasum -a 256 | shasum -a 256` run inside this folder, and the files are byte-for-byte copies.
