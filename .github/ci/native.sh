#!/bin/bash
# tree-sitter-cli 的 install.js 会直接访问 GitHub。按 npm 实际解析出的版本
# 放回两个 CLI，其余含生命周期的原生模块仍在 Guest 用本地 Node 头文件构建。
set -euo pipefail
for path in node_modules/{,tree-sitter-swift/node_modules/}tree-sitter-cli; do
  version=$(jq -r .version "$path/package.json")
  gzip -dc "$1/tree-sitter-$version.gz" >"$path/tree-sitter"
  chmod +x "$path/tree-sitter"
  "$path/tree-sitter" --version | grep -F "tree-sitter $version"
done
mapfile -t native < <(jq -r '.packages | to_entries[] | select(.value.hasInstallScript) |
  .key | split("node_modules/")[-1] | select(. != "tree-sitter-cli" and . != "fsevents")' package-lock.json | sort -u)
test "${#native[@]}" -gt 0
npm rebuild --offline "${native[@]}"
