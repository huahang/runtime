#!/bin/sh
# 使用 POSIX /bin/sh 执行, 确保在 Debian/Ubuntu (dash) 等最小化环境中都能直接运行.
#
# 复刻 Xray 上游 release.yml 与 scheduled-assets-update.yml 流程构建并安装发布包.
#
# 流程:
#   1. 将宿主机架构映射为 GOARCH 与官方资源名 (linux-64 / linux-arm64-v8a)
#   2. 使用指定 GOROOT (若传入) 以 CGO_ENABLED=0 静态编译 xray 二进制
#   3. 从 XTLS/Xray-rules-dat 下载 geoip-lite.dat (保存为 geoip.dat) 与
#      geosite.dat, 并逐一校验 sha256sum
#   4. 复制 README.md 与 LICENSE, 统一时间戳后打成 .zip 并生成 .dgst 校验文件
#   5. 将 .zip 与 .dgst 复制到 ARTIFACTS_DIR, 解压 .zip 到 INSTALL_DIR 并清理源码目录
#
# 可选环境变量:
#   GOROOT         - 指定 Go 工具链根目录 (如 /opt/go1.27.5)
#   SRC_DIR        - Xray 源码目录 (默认 /root/src/xray-core)
#   INSTALL_DIR    - 解压安装目录 (默认 /opt/xray)
#   ARTIFACTS_DIR  - 发布包导出目录 (默认 /artifacts)
#   RULES_BASE_URL - Xray-rules-dat 下载基地址
#

# -e: 任意命令返回非零退出码时立即终止脚本, 避免错误被忽略.
# -u: 引用未定义变量时立即报错退出, 防止空变量引发误操作.
set -eu

# 读取源码目录环境变量; 若未设置或为空, 则使用默认路径 /root/src/xray-core.
SRC_DIR=${SRC_DIR:-/root/src/xray-core}
# 读取安装目录环境变量; 若未设置或为空, 则使用默认路径 /opt/xray.
INSTALL_DIR=${INSTALL_DIR:-/opt/xray}
# 读取产物导出目录环境变量; 若未设置或为空, 则使用默认路径 /artifacts.
ARTIFACTS_DIR=${ARTIFACTS_DIR:-/artifacts}
# 读取 geo 数据下载基地址; 默认指向 XTLS/Xray-rules-dat 最新 GitHub Release 下载前缀.
RULES_BASE_URL=${RULES_BASE_URL:-https://github.com/XTLS/Xray-rules-dat/releases/latest/download}

# 若外部显式指定了 GOROOT (例如 Dockerfile 传入源码编译的 /opt/go1.27.5),
# 则强制优先使用该工具链, 避免误用系统自带 Go 编译器.
if [ -n "${GOROOT:-}" ]; then
    # 检查指定 GOROOT 下是否存在可执行的 go 二进制文件.
    if [ ! -x "$GOROOT/bin/go" ]; then
        # 未找到可执行 go 时向 stderr 输出错误并立即退出.
        echo "Go binary not found under GOROOT: $GOROOT" >&2
        exit 1
    fi
    # 导出 GOROOT 环境变量供子进程继承.
    export GOROOT
    # 将指定 Go 的 bin 目录前置到 PATH, 确保后续 go build 命中指定版本.
    PATH="$GOROOT/bin:$PATH"
    # 导出更新后的 PATH.
    export PATH
fi

# 通过 uname -m 获取当前构建机的硬件架构名称 (如 x86_64 或 aarch64).
host_arch=$(uname -m)
# 根据宿主机架构映射 Go 的 GOARCH 及上游 friendly-filenames.json 中定义的官方发布包名.
case "$host_arch" in
    # 64 位 x86 架构: GOARCH 为 amd64, 官方资源名为 linux-64 (产出 Xray-linux-64.zip).
    x86_64)
        goarch=amd64
        asset_name=linux-64
        ;;
    # 64 位 ARM 架构: GOARCH 为 arm64, 官方资源名为 linux-arm64-v8a (产出 Xray-linux-arm64-v8a.zip).
    aarch64)
        goarch=arm64
        asset_name=linux-arm64-v8a
        ;;
    # 遇到未支持的架构立即报错退出.
    *)
        echo "Unsupported architecture: $host_arch" >&2
        exit 1
        ;;
esac

# 切换到 Xray 源码根目录, 后续 git 与 go build 命令都在该目录执行.
cd "$SRC_DIR"
# 读取当前源码树的版本描述或短提交哈希 (--always 在无附注 tag 时回退到提交哈希,
# --dirty 在工作树有未提交改动时追加 -dirty), 与上游 release.yml 保持一致.
commid=$(git describe --always --dirty)
# 创建发布包暂存目录, 所有要打入 .zip 的文件都会收集到此目录.
mkdir -p build_assets

# 按上游 .github/workflows/release.yml 的 Linux 构建参数编译 Xray 主程序:
#   CGO_ENABLED=0     - 禁用 CGO, 生成纯静态链接二进制, 适配 distroless/static
#   GOOS=linux        - 显式指定目标操作系统为 Linux
#   GOARCH="$goarch"  - 显式指定目标 CPU 架构 (amd64 或 arm64)
#   -o build_assets/xray - 指定输出二进制文件路径
#   -trimpath         - 移除二进制中的本机绝对路径, 提升可复现性并避免泄露构建路径
#   -buildvcs=false   - 禁止 Go 自动写入 VCS 信息, 改由下方 -ldflags 统一注入
#   -gcflags="all=-l=4" - 调整编译器内联级别, 与上游发布配置一致
#   -ldflags=...      - 链接器参数:
#     -X github.com/xtls/xray-core/core.build=${commid}: 写入 xray version 显示的构建标识
#     -s: 去除符号表以减小二进制体积
#     -w: 去除 DWARF 调试信息以减小二进制体积
#     -buildid=: 清空构建 ID 以提升构建可复现性
#   -v ./main         - 打印编译包名并从 ./main 入口包编译
CGO_ENABLED=0 \
GOOS=linux \
GOARCH="$goarch" \
go build \
    -o build_assets/xray \
    -trimpath \
    -buildvcs=false \
    -gcflags="all=-l=4" \
    -ldflags="-X github.com/xtls/xray-core/core.build=${commid} -s -w -buildid=" \
    -v ./main

# 下载单个 geo 数据文件并用上游提供的 .sha256sum 校验完整性的辅助函数.
# 参数:
#   $1 (_src_name) - 上游发布文件名去掉 .dat 后的前缀 (如 geoip-lite 或 geosite)
#   $2 (_dst_name) - 保存到 build_assets/ 下的目标文件名 (如 geoip.dat 或 geosite.dat)
download_and_verify_dat() {
    # 保存上游资源名前缀.
    _src_name=$1
    # 保存本地输出文件名.
    _dst_name=$2

    # 先拉取上游 .sha256sum 校验文件;
    # 单独赋值给变量而非直接管道, 避免 POSIX sh 无 pipefail 时 curl 失败被 awk 掩盖.
    # curl 参数: -f HTTP>=400 时返回错误, -s 静默模式, -S 失败时显示错误, -L 跟随重定向.
    _sha_line=$(curl -fsSL "${RULES_BASE_URL}/${_src_name}.dat.sha256sum")
    # 从 "<sha256>  <filename>" 格式文本中提取第一列即 64 位十六进制 SHA256 值.
    _expected_sha=$(printf '%s\n' "$_sha_line" | awk '{print $1}')
    # 若解析出的校验值为空, 说明远端响应异常, 立即报错退出.
    if [ -z "$_expected_sha" ]; then
        echo "Empty sha256sum for ${_src_name}.dat" >&2
        exit 1
    fi

    # 下载对应的 .dat 数据文件并直接写入 build_assets/ 下的目标文件名.
    curl -fsSL -o "build_assets/${_dst_name}" "${RULES_BASE_URL}/${_src_name}.dat"
    # 计算刚下载文件的本地 SHA256 值并提取第一列哈希字符串.
    _actual_sha=$(sha256sum "build_assets/${_dst_name}" | awk '{print $1}')
    # 比对本地计算值与上游期望值; 不一致说明文件损坏或下载时上游刚好切换版本, 立即失败.
    if [ "$_actual_sha" != "$_expected_sha" ]; then
        echo "SHA256 mismatch for ${_dst_name}: expected ${_expected_sha}, got ${_actual_sha}" >&2
        exit 1
    fi
}

# 按上游 scheduled-assets-update.yml 约定: 下载 geoip-lite.dat 并重命名为 geoip.dat.
download_and_verify_dat geoip-lite geoip.dat
# 下载标准版 geosite.dat 并保存为 geosite.dat.
download_and_verify_dat geosite geosite.dat

# 复制上游文档 README.md 到发布包根目录, 与官方发布包内容保持一致.
cp README.md build_assets/README.md
# 复制上游许可证文件 LICENSE 到发布包根目录, 满足 MPL-2.0 分发要求.
cp LICENSE build_assets/LICENSE

# 构造官方命名格式的 zip 归档文件名 (Xray-linux-64.zip 或 Xray-linux-arm64-v8a.zip).
pkg_file="Xray-${asset_name}.zip"
# 构造对应的 OpenSSL 摘要校验文件名 (后缀 .dgst).
dgst_file="${pkg_file}.dgst"

# 在子 shell 中切换目录打包, 避免影响外层当前工作目录.
(
    # 进入暂存目录, 确保压缩包内文件位于归档根目录而非多一层 build_assets/.
    cd build_assets
    # 将包内所有文件修改时间统一为当年 1 月 1 日 00:00, 与上游 release.yml 一致以利于可复现打包.
    touch -mt "$(date +%Y01010000)" *
    # 使用最高压缩级别 (-9), 输出详细列表 (-v), 递归 (-r) 将当前目录打包为上级目录的 .zip 文件.
    zip -9vr "../${pkg_file}" .
)

# 清空或新建 .dgst 摘要文件, 避免重复运行时在旧内容后追加.
: > "$dgst_file"
# 依次使用上游 release.yml 规定的四种摘要算法计算压缩包哈希.
for method in md5 sha1 sha256 sha512; do
    # 调用 openssl dgst 计算当前算法的摘要; 单独存变量防止管道掩盖 openssl 失败.
    dgst_line=$(openssl dgst -"$method" "$pkg_file")
    # 去掉输出中的 "(文件名)" 部分 (将 "SHA2-256(file)= hash" 格式化为 "SHA2-256= hash"),
    # 再追加写入 .dgst 文件, 格式与上游官方发布一致.
    printf '%s\n' "$dgst_line" | sed 's/([^)]*)//g' >> "$dgst_file"
done

# 确认压缩包与摘要文件均已成功生成.
if [ ! -f "$pkg_file" ] || [ ! -f "$dgst_file" ]; then
    echo "Expected Xray package and digest for $asset_name" >&2
    exit 1
fi

# 创建安装目录与产物导出目录 (-p 确保多级目录自动创建且已存在时不报错).
mkdir -p "$INSTALL_DIR" "$ARTIFACTS_DIR"
# 将 .zip 发布包与 .dgst 校验文件复制到产物目录, 供 Docker artifacts 阶段与 CI 上传发布.
cp "$pkg_file" "$dgst_file" "$ARTIFACTS_DIR/"
# 将 .zip 解压到安装目录: -o 允许覆盖已有文件避免交互阻塞, -q 静默输出, -d 指定目标目录.
unzip -oq "$pkg_file" -d "$INSTALL_DIR"

# 校验解压后的安装目录中确实存在可执行的 xray 主程序, 防止权限丢失或损坏包进入运行时镜像.
if [ ! -x "$INSTALL_DIR/xray" ]; then
    echo "Expected executable $INSTALL_DIR/xray after unpacking $pkg_file" >&2
    exit 1
fi

# 删除源码目录前先切回根目录 /, 避免删除当前工作目录导致某些环境下后续操作异常.
cd /
# 彻底删除 Xray 源码目录及中间构建产物, 减小构建阶段体积并避免带入多余内容.
rm -rf "$SRC_DIR"
