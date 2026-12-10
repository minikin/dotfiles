# aws-sdk-swift-usage provenance

source: ~/.agents/skills (AWS agent skills, installed by the AWS CLI skills installer)
path: aws-sdk-swift-usage
package: aws-sdk-swift-usage
version: v1
tree-sha256: fce2258090493d5c134f6ba9888007a445982f4ded8a839f234e673abc00c8c7

Copied 2026-12-10. The installer records no git commit, so the version comes from its `.aws-skill-metadata`, which is not copied. The tree hash is the output of `find . -type f ! -name PROVENANCE.md -print0 | LC_ALL=C sort -z | xargs -0 shasum -a 256 | shasum -a 256` run inside this folder, and the files are byte-for-byte copies.
