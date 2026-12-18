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
# SQL 的生成器固定在 0.26.3。只替换 npx 下载命令，原生编译仍由 npm 调用。
sql=node_modules/@derekstride/tree-sitter-sql
cli="$1/tree-sitter-0.26.3.gz"
echo "4f65c8d9ba32a3e37198302569b3306f037f12d8313e3f28cdf1b80c9f2b3a3a  $cli" | sha256sum --strict -c -
(
  cd "$sql"
  jq -e '.scripts.install == "npx --yes --package=tree-sitter-cli@v0.26.3 -- tree-sitter generate && node-gyp-build"' package.json >/dev/null
  gzip -dc "$cli" > .ci-tree-sitter
  chmod +x .ci-tree-sitter
  ./.ci-tree-sitter --version | grep -E '^tree-sitter 0[.]26[.]3( |$)'
  cp package.json .ci-original.json
  jq '.scripts.install = "./.ci-tree-sitter generate && node-gyp-build"' .ci-original.json >package.json
)
trap 'mv "$sql/.ci-original.json" "$sql/package.json"; rm -f "$sql/.ci-tree-sitter"' EXIT
mapfile -t native < <(jq -r '.packages | to_entries[] | select(.value.hasInstallScript) |
  .key | split("node_modules/")[-1] | select(. != "tree-sitter-cli" and . != "fsevents")' package-lock.json | sort -u)
test "${#native[@]}" -gt 0
npm rebuild --offline "${native[@]}"
test -s "$sql/src/parser.c"
node -e 'require("./node_modules/@derekstride/tree-sitter-sql/build/Release/tree_sitter_sql_binding.node")'
