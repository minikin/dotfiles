# aws-app-monetization provenance

source: ~/.agents/skills (AWS agent skills, installed by the AWS CLI skills installer)
path: aws-app-monetization
package: aws-app-monetization
version: v1
tree-sha256: d254fa74627781d097377c6c24133a4406625594ce6247bdfea8b3a93ef74888

Copied 2026-12-10. The installer records no git commit, so the version comes from its `.aws-skill-metadata`, which is not copied. The tree hash is the output of `find . -type f ! -name PROVENANCE.md -print0 | LC_ALL=C sort -z | xargs -0 shasum -a 256 | shasum -a 256` run inside this folder, and the files are byte-for-byte copies.
