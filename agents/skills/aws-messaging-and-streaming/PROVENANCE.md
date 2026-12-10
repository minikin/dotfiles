# aws-messaging-and-streaming provenance

source: ~/.agents/skills (AWS agent skills, installed by the AWS CLI skills installer)
path: aws-messaging-and-streaming
package: aws-messaging-and-streaming
version: v4
tree-sha256: 2e911a8f2a799dde9b88f8b6bf35eba8807f1d017bf5c7bcd5834043c6a24231

Copied 2026-12-10. The installer records no git commit, so the version comes from its `.aws-skill-metadata`, which is not copied. The tree hash is the output of `find . -type f ! -name PROVENANCE.md -print0 | LC_ALL=C sort -z | xargs -0 shasum -a 256 | shasum -a 256` run inside this folder, and the files are byte-for-byte copies.
