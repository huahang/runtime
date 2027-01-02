#!/bin/sh
# 使用 POSIX /bin/sh 执行, 确保在 Debian/Ubuntu (dash) 等最小化环境中都能直接运行.
#
# 构建并安装 V2Ray 发布包.
#
# 流程:
#   1. 将宿主机架构映射为 V2Ray 发布脚本使用的架构名 (amd64 / arm64)
#   2. 使用指定 GOROOT (若传入) 以 CGO_ENABLED=0 调用上游 release/user-package.sh
#   3. 校验恰有一个产物归档, 复制到 ARTIFACTS_DIR 并解压到 INSTALL_DIR
#   4. 校验可执行文件存在后清理源码目录
#
# 可选环境变量:
#   GOROOT        - 指定 Go 工具链根目录 (如 /opt/go1.27.5)
#   SRC_DIR       - V2Ray 源码目录 (默认 /root/src/v2ray-core)
#   INSTALL_DIR   - 解压安装目录 (默认 /opt/v2ray)
#   ARTIFACTS_DIR - 发布包导出目录 (默认 /artifacts)
#

# -e: 任意命令返回非零退出码时立即终止脚本, 避免错误被吞掉并继续执行.
# -u: 引用未定义变量时立即报错退出, 防止因拼写错误或空变量导致误删等风险.
set -eu

# 读取源码目录环境变量; 若未设置或为空, 则使用默认路径 /root/src/v2ray-core.
SRC_DIR=${SRC_DIR:-/root/src/v2ray-core}
# 读取安装目录环境变量; 若未设置或为空, 则使用默认路径 /opt/v2ray.
INSTALL_DIR=${INSTALL_DIR:-/opt/v2ray}
# 读取产物导出目录环境变量; 若未设置或为空, 则使用默认路径 /artifacts.
ARTIFACTS_DIR=${ARTIFACTS_DIR:-/artifacts}

# 若外部显式指定了 GOROOT (例如 Dockerfile 传入源码编译的 /opt/go1.27.5),
# 则强制优先使用该工具链, 避免误用宿主机/系统自带的 Go 编译器.
if [ -n "${GOROOT:-}" ]; then
    # 检查指定 GOROOT 下是否存在可执行的 go 二进制文件.
    if [ ! -x "$GOROOT/bin/go" ]; then
        # 未找到可执行 go 时输出错误到标准错误流 (stderr) 并以非零状态码退出.
        echo "Go binary not found under GOROOT: $GOROOT" >&2
        exit 1
    fi
    # 导出 GOROOT 环境变量, 使后续子进程 (如 user-package.sh 和 go 命令) 都能读取.
    export GOROOT
    # 将指定 Go 的 bin 目录前置到 PATH, 确保调用 go 时优先命中该版本.
    PATH="$GOROOT/bin:$PATH"
    # 导出更新后的 PATH 供所有子进程继承.
    export PATH
fi

# 通过 uname -m 获取当前构建机的硬件架构名称 (如 x86_64 或 aarch64).
host_arch=$(uname -m)
# 将 uname -m 输出的架构名映射为 V2Ray 上游 release/user-package.sh 识别的参数名.
case "$host_arch" in
    # 64 位 x86 架构映射为 amd64.
    x86_64) package_arch=amd64 ;;
    # 64 位 ARM 架构映射为 arm64.
    aarch64) package_arch=arm64 ;;
    # 遇到其他未显式支持的架构时立即报错退出, 避免静默产出错误架构包.
    *)
        echo "Unsupported architecture: $host_arch" >&2
        exit 1
        ;;
esac

# 切换到 V2Ray 源码根目录, 上游发布脚本要求在仓库根目录下运行.
cd "$SRC_DIR"
# 调用 V2Ray 上游发布打包脚本:
#   CGO_ENABLED=0   - 禁用 CGO, 生成纯静态链接二进制, 确保可在 distroless/static 中运行
#   "$package_arch" - 目标架构 (amd64 或 arm64)
#   nosource        - 打包时不包含源码归档, 减小发布包体积
#   tgz             - 指定产出 .tar.gz 压缩格式
CGO_ENABLED=0 ./release/user-package.sh "$package_arch" nosource tgz

# 创建安装目录与产物导出目录 (-p 确保多级目录自动创建且目录已存在时不报错).
mkdir -p "$INSTALL_DIR" "$ARTIFACTS_DIR"
# 利用位置参数展开通配符, 匹配上游脚本生成的发布包文件 (形如 v2ray-custom-amd64-<timestamp>.tar.gz).
set -- "$SRC_DIR"/v2ray-custom-"$package_arch"-*
# 校验匹配到的文件数量必须恰好为 1 且确实为普通文件:
# 若未匹配到任何文件, POSIX sh 会保留原通配符字符串, [ ! -f "$1" ] 会将其拦下;
# 若匹配到多个残留包, [ "$#" -ne 1 ] 会将其拦下.
if [ "$#" -ne 1 ] || [ ! -f "$1" ]; then
    # 产物数量异常时向 stderr 输出提示并终止构建.
    echo "Expected exactly one V2Ray package for $package_arch" >&2
    exit 1
fi

# 将生成的 V2Ray 压缩包复制到产物目录, 供 Docker artifacts 阶段与 CI 上传发布.
cp "$1" "$ARTIFACTS_DIR/"
# 将压缩包解压到安装目录 (-C 指定解压目标目录), 供最终 distroless 镜像复制.
tar xf "$1" -C "$INSTALL_DIR"

# 校验解压后的安装目录中确实存在可执行的 v2ray 主程序, 防止损坏包进入运行时镜像.
if [ ! -x "$INSTALL_DIR/v2ray" ]; then
    # 缺少可执行文件时向 stderr 报错并退出.
    echo "Expected executable $INSTALL_DIR/v2ray after unpacking $1" >&2
    exit 1
fi

# 删除源码目录前先切回根目录 /, 避免删除当前工作目录导致某些环境下后续操作异常.
cd /
# 彻底删除 V2Ray 源码目录及中间构建文件, 缩小构建阶段体积并避免带入多余内容.
rm -rf "$SRC_DIR"
