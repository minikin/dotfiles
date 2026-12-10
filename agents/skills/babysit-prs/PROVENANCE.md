# babysit-prs provenance

source: ~/.agents/skills (local skill, no upstream repository)
path: babysit-prs
package: babysit-prs
version: unversioned
tree-sha256: 2e2994e98a43ed23383c520f5a1eaf5a4e20f551cad400307f7140fbe4c8139b

Copied 2026-12-10. The skill has no package record, so the tree hash pins it. The tree hash is the output of `find . -type f ! -name PROVENANCE.md -print0 | LC_ALL=C sort -z | xargs -0 shasum -a 256 | shasum -a 256` run inside this folder, and the files are byte-for-byte copies.
