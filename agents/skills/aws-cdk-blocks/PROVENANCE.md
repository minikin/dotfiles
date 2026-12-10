# aws-cdk-blocks provenance

source: ~/.agents/skills (AWS agent skills, installed by the AWS CLI skills installer)
path: aws-cdk-blocks
package: aws-cdk-blocks
version: v1
tree-sha256: 6570bb791d8aac8526a680de0ce509dbad642f49576534e4b9c4015ce49ad662

Copied 2026-12-10. The installer records no git commit, so the version comes from its `.aws-skill-metadata`, which is not copied. The tree hash is the output of `find . -type f ! -name PROVENANCE.md -print0 | LC_ALL=C sort -z | xargs -0 shasum -a 256 | shasum -a 256` run inside this folder, and the files are byte-for-byte copies.
