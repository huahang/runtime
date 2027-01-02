#!/bin/sh
# 使用 POSIX /bin/sh 执行, 确保在各类精简容器和 CI 环境中无需 bash 即可运行.
#
# 校验 V2Ray 与 Xray 安装包里的 geo 数据文件.
#
# 避免下载失败的错误页或损坏文件进入镜像和 GitHub Release.
#
# 用法: scripts/geodata.sh [v2ray|xray] <解压后的安装包目录>
#

# -e: 任意命令失败立即退出, 确保任一检查不通过都会阻断 CI.
# -u: 引用未定义变量时立即报错退出, 防止空路径等低级错误.
set -eu

# 定义各 geo 数据文件的最小合法字节数阈值.
# 正常 protobuf 数据文件远大于一份 HTML 错误页; 阈值取得较宽, 专门拦截明显损坏或截断的内容.
# 完整或精简版 geoip.dat 的最小体积阈值 (约 1 MB; 当前上游文件通常在 2 MB 以上).
GEOIP_MIN_BYTES=1000000
# V2Ray 附带的精简中国与私有网段库 geoip-only-cn-private.dat 的最小体积阈值 (约 10 KB).
GEOIP_CN_MIN_BYTES=10000
# 域名规则库 geosite.dat 的最小体积阈值 (约 100 KB; 当前上游文件通常在数 MB 级别).
GEOSITE_MIN_BYTES=100000

# 解析命令行参数, 兼容单参数 (默认校验 v2ray) 与双参数 (显式指定 v2ray 或 xray) 两种调用方式.
if [ "$#" -eq 1 ]; then
    # 仅传 1 个参数时默认按 v2ray 发布包校验, 保持向后兼容.
    _verify_kind=v2ray
    # 第 1 个参数即为解压后的目录路径.
    _verify_dir=$1
elif [ "$#" -eq 2 ]; then
    # 传 2 个参数时, 第 1 个参数为包类型 (v2ray 或 xray).
    _verify_kind=$1
    # 第 2 个参数为解压后的目录路径.
    _verify_dir=$2
else
    # 参数个数不符合要求时打印用法到 stderr 并报错退出.
    echo "Usage: $0 [v2ray|xray] <directory>" >&2
    exit 1
fi

# 校验单个 .dat 文件是否存在, 体积是否达标, 以及头部是否为合法 protobuf 而非 HTML 错误页.
# 参数:
#   $1 (_dat_file)      - 待校验 .dat 文件的完整路径
#   $2 (_dat_min_bytes) - 该文件允许的最小字节数
verify_dat() {
    # 保存待校验文件路径.
    _dat_file=$1
    # 保存最小合法字节数阈值.
    _dat_min_bytes=$2

    # 1. 存在性检查: 确认路径存在且为普通文件.
    if [ ! -f "$_dat_file" ]; then
        echo "Missing geo data file: $_dat_file" >&2
        exit 1
    fi

    # 2. 体积检查: 使用 wc -c 统计字节数, 通过重定向避免输出文件名, 并用 tr 删除前导空白.
    _dat_size=$(wc -c < "$_dat_file" | tr -d ' ')
    # 若实际字节数小于阈值, 说明文件被截断或实为错误响应页, 立即拦截.
    if [ "$_dat_size" -lt "$_dat_min_bytes" ]; then
        echo "Geo data file too small: $_dat_file ($_dat_size bytes)" >&2
        exit 1
    fi

    # 3. 内容特征检查: 读取文件前 15 字节, 拦截常见的网关/CDN HTML 错误页.
    # 2>/dev/null 抑制 dd 的统计输出.
    _dat_prefix=$(dd if="$_dat_file" bs=15 count=1 2>/dev/null)
    # 若开头包含 '<', 'DOCTYPE', 'Gateway' 或 'html' 特征, 判定为网页错误内容而非数据文件.
    case "$_dat_prefix" in
        '<'*|*'DOCTYPE'*|*'Gateway'*|*'html'*)
            echo "Geo data file looks like HTML, not protobuf: $_dat_file" >&2
            exit 1
            ;;
    esac

    # 4. Protobuf 线格式首字节检查:
    # 使用 od 读取首字节 (-An 不打印偏移地址, -tu1 按无符号 1 字节十进制输出, -N1 只读 1 字节),
    # 并用 tr 去掉空白字符.
    _dat_first_byte=$(od -An -tu1 -N1 "$_dat_file" | tr -d ' ')
    # GeoIPList / GeoSiteList 的第一个字段均为 field 1, wire type 2 (length-delimited),
    # 编码后的 tag 字节固定为 (1 << 3) | 2 = 0x0a = 十进制 10.
    if [ "$_dat_first_byte" != "10" ]; then
        echo "Geo data file is not protobuf: $_dat_file (first byte $_dat_first_byte)" >&2
        exit 1
    fi
}

# 按包类型分别校验该发布包应包含的 geo 数据文件集合.
case "$_verify_kind" in
    # V2Ray 发布包包含 geoip.dat, geoip-only-cn-private.dat 和 geosite.dat 三个数据文件.
    v2ray)
        verify_dat "$_verify_dir/geoip.dat" "$GEOIP_MIN_BYTES"
        verify_dat "$_verify_dir/geoip-only-cn-private.dat" "$GEOIP_CN_MIN_BYTES"
        verify_dat "$_verify_dir/geosite.dat" "$GEOSITE_MIN_BYTES"
        ;;
    # Xray 发布包包含 geoip.dat (来自 geoip-lite.dat) 和 geosite.dat 两个数据文件.
    xray)
        verify_dat "$_verify_dir/geoip.dat" "$GEOIP_MIN_BYTES"
        verify_dat "$_verify_dir/geosite.dat" "$GEOSITE_MIN_BYTES"
        ;;
    # 未知的包类型立即报错退出, 避免静默跳过校验.
    *)
        echo "Unknown package type: $_verify_kind (expected v2ray or xray)" >&2
        exit 1
        ;;
esac
