# aws-serverless provenance

source: ~/.agents/skills (AWS agent skills, installed by the AWS CLI skills installer)
path: aws-serverless
package: aws-serverless
version: v8
tree-sha256: eaa67ea5a60159a95f8a81b21a545f7e53df4b92dcddda698418d411c168ed8e

Copied 2026-12-10. The installer records no git commit, so the version comes from its `.aws-skill-metadata`, which is not copied. The tree hash is the output of `find . -type f ! -name PROVENANCE.md -print0 | LC_ALL=C sort -z | xargs -0 shasum -a 256 | shasum -a 256` run inside this folder, and the files are byte-for-byte copies.
