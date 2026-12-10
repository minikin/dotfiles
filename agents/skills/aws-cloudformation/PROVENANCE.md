# aws-cloudformation provenance

source: ~/.agents/skills (AWS agent skills, installed by the AWS CLI skills installer)
path: aws-cloudformation
package: aws-cloudformation
version: v3
tree-sha256: 18c4fab69322a7413847e43814a003635b2e73f8659f31c0995778bfd7e5c7b2

Copied 2026-12-10. The installer records no git commit, so the version comes from its `.aws-skill-metadata`, which is not copied. The tree hash is the output of `find . -type f ! -name PROVENANCE.md -print0 | LC_ALL=C sort -z | xargs -0 shasum -a 256 | shasum -a 256` run inside this folder, and the files are byte-for-byte copies.
