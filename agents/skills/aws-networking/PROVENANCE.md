# aws-networking provenance

source: ~/.agents/skills (AWS agent skills, installed by the AWS CLI skills installer)
path: aws-networking
package: aws-networking
version: v2
tree-sha256: fe55a070c97f217852522dbdd25f331b6c0a566a2c2bbe0e06b7f416b1e6cb37

Copied 2026-12-10. The installer records no git commit, so the version comes from its `.aws-skill-metadata`, which is not copied. The tree hash is the output of `find . -type f ! -name PROVENANCE.md -print0 | LC_ALL=C sort -z | xargs -0 shasum -a 256 | shasum -a 256` run inside this folder, and the files are byte-for-byte copies.
