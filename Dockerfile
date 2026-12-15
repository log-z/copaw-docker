# ==================== QwenPaw Docker 镜像 ====================
#
# 构建参数说明:
#   QWENPAW_VERSION          - QwenPaw 版本 (默认: latest)
#   QWENPAW_EXTRAS           - 额外可选扩展，用逗号分隔
#                              (例如: local,hub,qwenpaw-data,whisper,codex,qoder,sip,sip-livekit)
#                              注意: 自 v2.0.0 起 ollama 已内置(经 agentscope[model-ollama])，不再是 extras；
#                                    llamacpp/mlx 已在旧版本移除；
#                                    自 v2.3.0.post1 起 full 不包含 codex,qoder，需要时显式添加。
#                                    自 v2.3.1 起 full 不再包含 local,whisper(本地模型/本地转写改为内置插件，
#                                    extra 仅提供其 Python 依赖)，需要时显式添加。
#   QWENPAW_INCLUDE_CHANNELS - 是否预装 channels 扩展 (默认: true)
#                              v2.3.0 起所有官方频道 SDK 移出核心依赖，改为 channels extra。
#                              预装后频道开箱即用，不会在首次启用时联网安装依赖；
#                              设为 false 可减小镜像（实测解压后约 147MB、镜像层约 13MB），
#                              但启用频道时需要外网。
#
# 使用示例:
#   # 基础镜像（含频道支持与 Node.js，用于 MCP）
#   docker build --build-arg QWENPAW_VERSION=latest -t qwenpaw:latest .
#
#   # 带本地模型支持 (huggingface)
#   docker build --build-arg QWENPAW_VERSION=latest --build-arg QWENPAW_EXTRAS=local -t qwenpaw:local .
#
#   # 带 Hub / QwenPaw Data / 全量扩展
#   docker build --build-arg QWENPAW_EXTRAS=full -t qwenpaw:full .
#
#   # 极简镜像（不预装频道 SDK，实测镜像层约省 13MB）
#   docker build --build-arg QWENPAW_INCLUDE_CHANNELS=false -t qwenpaw:slim .
#
# 注意:
#   - 扩展会显著增加镜像大小，请按需选择
#   - Node.js 24.x LTS 已预装用于 MCP 功能，约增加 150MB

# ==================== 构建阶段 ====================
FROM python:3.13-slim AS builder

# 安装 uv（从官方多架构镜像复制二进制文件）
COPY --from=ghcr.io/astral-sh/uv:latest /uv /usr/local/bin/uv

# 设置构建参数
ARG QWENPAW_VERSION="latest"
ARG QWENPAW_EXTRAS=""
# 预装频道 SDK（v2.3.0+ 才有 channels extra；旧版本会自动忽略，不会报错）
ARG QWENPAW_INCLUDE_CHANNELS="true"

# 设置工作目录
WORKDIR /build

# 安装构建依赖
RUN apt-get update && \
    apt-get install -y --no-install-recommends \
        gcc \
        g++ \
        && rm -rf /var/lib/apt/lists/*

# 安装 QwenPaw 及其依赖（支持动态版本指定和扩展）
# 附带预装 six: QwenPaw Creator 插件的依赖链为 Creator → oss2 → six，
# 而 oss2 未在依赖清单中声明 six（假定系统已预装）。缺失时插件状态为 inactive，
# 启用时报告 "Plugin 'qwenpaw-creator' is missing dependencies: six"，故此处显式补上。
RUN if [ "$QWENPAW_INCLUDE_CHANNELS" = "true" ]; then extras="channels"; else extras=""; fi; \
    if [ -n "$QWENPAW_EXTRAS" ]; then extras="${extras:+$extras,}$QWENPAW_EXTRAS"; fi; \
    echo "Resolved extras: [$extras]"; \
    pkg="qwenpaw"; \
    if [ -n "$extras" ]; then pkg="$pkg[$extras]"; fi; \
    if [ "$QWENPAW_VERSION" != "latest" ]; then pkg="$pkg==${QWENPAW_VERSION}"; fi; \
    uv pip install --no-cache-dir --system "pip>=26.3" "certifi>=2026.10.19" "six>=1.17.0" "$pkg"

# ==================== 运行阶段 ====================
FROM python:3.13-slim

# 重新声明构建参数，使其可用于 LABEL
ARG QWENPAW_VERSION="latest"

# 设置标签
LABEL maintainer="log-z@github.com"
LABEL description="QwenPaw - Personal Assistant based on AgentScope"
LABEL version="${QWENPAW_VERSION}"

# 设置环境变量
ENV PYTHONUNBUFFERED=1 \
    PYTHONDONTWRITEBYTECODE=1 \
    # QwenPaw 特定环境变量
    QWENPAW_WORKING_DIR="/data/qwenpaw" \
    QWENPAW_CONFIG_FILE="config.json" \
    QWENPAW_LOG_LEVEL="INFO" \
    QWENPAW_RUNNING_IN_CONTAINER=1 \
    QWENPAW_PORT=8088 \
    QWENPAW_LOCAL_MODEL_UPGRADE_MARKER=/tmp/.local-model-upgrade-checked \
    TZ=Asia/Shanghai

# 创建非 root 用户（在安装软件之前创建，避免 GID 被占用）
# 固定 UID/GID 为 999
RUN groupadd -r -g 999 qwenpaw && \
    useradd -r -u 999 -g 999 -d /data/qwenpaw -s /sbin/nologin -c "QwenPaw user" qwenpaw

# 安装运行时依赖
RUN apt-get update && \
    apt-get install -y --no-install-recommends \
        curl \
        ca-certificates \
        git \
        && rm -rf /var/lib/apt/lists/*

# 安装 Node.js 24.x LTS (用于 MCP 功能支持) 并升级 npm 修复漏洞
RUN install -m 0755 -d /etc/apt/keyrings && \
    curl -fsSL https://deb.nodesource.com/gpgkey/nodesource-repo.gpg.key -o /etc/apt/keyrings/nodesource.gpg && \
    echo "deb [signed-by=/etc/apt/keyrings/nodesource.gpg] https://deb.nodesource.com/node_24.x nodistro main" > /etc/apt/sources.list.d/nodesource.list && \
    apt-get update && \
    apt-get install -y --no-install-recommends nodejs && \
    npm install -g npm@latest && \
    npm cache clean --force && \
    rm -rf /var/lib/apt/lists/*

# 安装 Chromium 及依赖（无头模式，用于 MCP 浏览器功能）
RUN apt-get update && \
    apt-get install -y --no-install-recommends \
        chromium \
        fonts-liberation \
        fonts-noto-color-emoji \
        fonts-wqy-zenhei \
        fonts-wqy-microhei \
        && rm -rf /var/lib/apt/lists/* \
        && sed -i 's/^CHROMIUM_FLAGS=""/CHROMIUM_FLAGS="--no-sandbox --remote-debugging-address=127.0.0.1"/' /usr/bin/chromium

# 设置 Chromium 相关环境变量
ENV CHROME_BIN=/usr/bin/chromium \
    CHROME_PATH=/usr/bin/chromium \
    PLAYWRIGHT_CHROMIUM_EXECUTABLE_PATH=/usr/bin/chromium \
    PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD=1

# 从构建阶段复制 Python 包
RUN rm -rf /usr/local/lib/python3.13/site-packages
COPY --chown=qwenpaw:qwenpaw --from=builder /usr/local/lib/python3.13/site-packages /usr/local/lib/python3.13/site-packages
COPY --from=builder /usr/local/bin /usr/local/bin

# 临时修复容器内 securityfs 不可读导致 Landlock 误判
COPY scripts/patch-sandbox-landlock-probe.py /usr/local/bin/patch-sandbox-landlock-probe.py
RUN python3 /usr/local/bin/patch-sandbox-landlock-probe.py

# 通过软链接实现持久化设置和备份
# SECRET_DIR: {WORKING_DIR}.secret → 卷内 .runtime 目录
# BACKUP_DIR: {WORKING_DIR}.backups → 卷内 .backups 目录
RUN mkdir -p /data/qwenpaw/.runtime /data/qwenpaw/.backups && \
    ln -sf /data/qwenpaw/.runtime /data/qwenpaw.secret && \
    ln -sf /data/qwenpaw/.backups /data/qwenpaw.backups

# 兼容旧版 CoPaw 命名（因为从 v1.1.0 开始 CoPaw 改名为 QwenPaw）
RUN ln -sf /usr/local/bin/qwenpaw /usr/local/bin/copaw && \
    ln -sf /usr/local/lib/python3.13/site-packages/qwenpaw /usr/local/lib/python3.13/site-packages/copaw && \
    ln -sf /data/qwenpaw /data/copaw && \
    ln -sf /data/qwenpaw/.runtime /data/copaw.secret && \
    chown -h qwenpaw:qwenpaw /usr/local/lib/python3.13/site-packages/copaw

# 设置目录所有权
RUN chown -R qwenpaw:qwenpaw /data/qwenpaw

# 设置工作目录
WORKDIR /data/qwenpaw

# 复制启动脚本和健康检查脚本
COPY --chown=qwenpaw:qwenpaw scripts/entrypoint.sh /usr/local/bin/entrypoint.sh
COPY --chown=qwenpaw:qwenpaw scripts/healthcheck.sh /usr/local/bin/healthcheck.sh
COPY --chown=qwenpaw:qwenpaw scripts/migrate-legacy-dir.sh /usr/local/bin/migrate-legacy-dir.sh

# 设置脚本权限
RUN chmod +x /usr/local/bin/entrypoint.sh /usr/local/bin/healthcheck.sh /usr/local/bin/migrate-legacy-dir.sh

# 切换到非 root 用户
USER qwenpaw

# 暴露端口
EXPOSE 8088

# 设置数据卷
VOLUME ["/data/qwenpaw"]

# 入口点
ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]

# 默认命令（监听所有网络接口，使用 QWENPAW_PORT 环境变量）
CMD ["sh", "-c", "exec qwenpaw app --host 0.0.0.0 --port ${QWENPAW_PORT}"]
