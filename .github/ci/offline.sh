#!/bin/bash
# 在一次性 VM 中以普通用户解包，只读取当前 job 需要的依赖。
set -euo pipefail
tools="$RUNNER_TEMP/mem"
mkdir "$tools"
groups=(common.tar.zst)
case "$GITHUB_JOB" in
  sync-hub) ;;
  build|clean-room-deps) groups+=(npm.tar.zst) ;;
  chroma-recycle-gate) groups+=(npm.tar.zst chroma.tar.zst) ;;
  sync-api) groups+=(npm.tar.zst postgres.tar) ;;
  server-runtime-e2e-docker) groups+=(npm.tar.zst docker.tar.zst) ;;
  *) exit 2 ;;
esac
# npm 展开大量小文件。仅在本次 VM 内使用限额 tmpfs，避免两个槽位争用磁盘。
if [[ $GITHUB_JOB != sync-hub ]]; then
  for dir in "$tools/npm" node_modules; do
    mkdir "$dir"
    sudo mount -t tmpfs -o "size=2G,nodev,nosuid,uid=$(id -u),gid=$(id -g),mode=0755" tmpfs "$dir"
  done
fi
sudo cat /dev/disk/by-id/virtio-nucci-deps | tar -C "$tools" -xf - groups.sha256 "${groups[@]}"
(
  cd "$tools"
  sha256sum --strict --ignore-missing -c groups.sha256
  for file in *.tar.zst; do tar -xf "$file"; done
)
sha256sum --strict -c "$tools/common/lock.sha256"
echo "$tools/common" >>"$GITHUB_PATH"
echo "BUN_CONFIG_REGISTRY=$(cat "$tools/common/registry")" >>"$GITHUB_ENV"
echo "BUN_INSTALL_CACHE_DIR=$tools/common/bun-cache" >>"$GITHUB_ENV"
"$tools/common/bun" --version
# sync-hub 原本使用 runner 自带的 Node，Vitest 4 和 Wrangler 需要新版本。
if [[ $GITHUB_JOB == sync-hub ]]; then
  node --version
  exit 0
fi

node="$tools/node-v20.20.2-linux-x64"
tar -C "$tools" -xJf "$tools/common/node-v20.20.2-linux-x64.tar.xz"
export PATH="$node/bin:$tools/common:$PATH"
echo "$node/bin" >>"$GITHUB_PATH"
node --version
export npm_config_cache="$tools/npm/cache" npm_config_offline=true npm_config_nodedir="$node" npm_config_update_notifier=false
npm_config_registry=$(cat "$tools/common/registry")
export npm_config_registry
printf 'npm_config_cache=%s\nnpm_config_registry=%s\nnpm_config_offline=true\nnpm_config_update_notifier=false\n' \
  "$npm_config_cache" "$npm_config_registry" >>"$GITHUB_ENV"
cp "$tools/npm/package-lock.json" .
npm ci --offline --ignore-scripts --no-audit --no-fund
bash .github/ci/native.sh "$tools/npm"

case "$GITHUB_JOB" in
  chroma-recycle-gate)
    echo "$tools/chroma" >>"$GITHUB_PATH"
    echo "UV_PYTHON_INSTALL_DIR=$tools/chroma/python" >>"$GITHUB_ENV"
    echo "UV_CACHE_DIR=$tools/chroma/cache" >>"$GITHUB_ENV"
    echo "UV_DEFAULT_INDEX=$(cat "$tools/chroma/index")" >>"$GITHUB_ENV"
    echo "UV_OFFLINE=1" >>"$GITHUB_ENV"
    model="$HOME/.cache/chroma/onnx_models/all-MiniLM-L6-v2"
    mkdir -p "$model"
    cp "$tools/chroma/onnx.tar.gz" "$model/"
    ;;
  sync-api)
    # Actions services 会在 checkout 之前拉镜像，在载入只读盘后再启动同一服务。
    docker load -i "$tools/postgres.tar"
    docker run -d --pull=never --name sync-postgres -p 127.0.0.1:5432:5432 \
      -e POSTGRES_USER=postgres -e POSTGRES_PASSWORD=postgres -e POSTGRES_DB=sync_api_test \
      --health-cmd 'pg_isready -U postgres -d sync_api_test' --health-interval 10s \
      --health-timeout 5s --health-retries 5 postgres:16
    for attempt in {1..60}; do
      if [[ $(docker inspect -f '{{.State.Health.Status}}' sync-postgres) == healthy ]]; then exit 0; fi
      sleep 1
    done
    docker logs sync-postgres
    exit 1
    ;;
  server-runtime-e2e-docker)
    docker load -i "$tools/docker/node.tar"
    docker load -i "$tools/docker/services.tar"
    rm "$tools/docker/"{node,services}.tar
    cp "$tools/npm/"tree-sitter-*.gz .github/ci/native.sh "$tools/docker/"
    cp "$tools/common/registry" "$tools/docker/"
    mv "$tools/docker" docker/claude-mem/offline
    # Build 生成的 Bun 安装树不能带入容器中的 npm 安装。
    printf '\nplugin/node_modules/\n' >>.dockerignore
    # 只替换下载层。基线变动须先复核依赖，入口、用户、挂载和 E2E 断言沿用原文件。
    file=docker/claude-mem/Dockerfile
    echo "9fa7f9d960b6085c3d6c2cbae731ebf8bf5b086bc6bc343b5669886d83734e33  $file" | sha256sum -c -
    sed -i '
      /^RUN apt-get update/,/apt-get clean/c\
COPY --chown=node:node docker/claude-mem/offline /offline\
RUN dpkg -i /offline/debs/*.deb
      /^RUN curl .*bun.sh/,/chmod .*bun/c\
RUN mkdir -p /usr/local/bun/bin && tar -xOf /offline/bun-runtime.tgz package/bin/bun > /usr/local/bun/bin/bun && chmod 755 /usr/local/bun/bin/bun && test "$(/usr/local/bun/bin/bun --version)" = "$BUN_VERSION"
      /^RUN set -eux/,/chmod .*uvx/c\
RUN tar -C /usr/local/bin --strip-components=1 -xzf /offline/uv-runtime.tar.gz && uv --version | grep -F "$UV_VERSION"\
ENV npm_config_offline=true npm_config_cache=/offline/cache npm_config_nodedir=/usr/local npm_config_update_notifier=false
      s|^RUN npm install -g|RUN npm --registry="$(cat /offline/registry)" install -g|
      s|npm install --omit=dev --legacy-peer-deps|npm --registry="$(cat /offline/registry)" install --omit=dev --legacy-peer-deps --ignore-scripts \&\& bash /offline/native.sh /offline|
    ' "$file"
    ;;
esac
