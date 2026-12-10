# visual-pr provenance

source: ~/.agents/skills (local skill, no upstream repository)
path: visual-pr
package: visual-pr
version: unversioned
tree-sha256: ba1219af74641c976e4ee9917231cde808ad0994ff492d35164946c758e4999e

Copied 2026-12-10. The skill has no package record, so the tree hash pins it. The tree hash is the output of `find . -type f ! -name PROVENANCE.md -print0 | LC_ALL=C sort -z | xargs -0 shasum -a 256 | shasum -a 256` run inside this folder, and the files are byte-for-byte copies.
