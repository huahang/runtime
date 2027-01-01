#!/bin/sh
#
# 校验 V2Ray 安装包里的 geo 数据文件.
#
# 上游 release/user-package.sh 使用不带 --fail 的 curl 拉取这些文件.
# HTTP 错误页也会被写成 .dat, 且 curl 仍返回 0. CI 用本脚本拦住这类内容,
# 避免坏文件进入镜像和 GitHub Release.
#
# 用法: scripts/geodata.sh <解压后的安装包目录>
#
set -eu

# 正常文件远大于一份 HTML 错误页. 阈值取得比较宽, 只挡住明显损坏的内容.
GEOIP_MIN_BYTES=1000000
GEOIP_CN_MIN_BYTES=10000
GEOSITE_MIN_BYTES=100000

if [ "$#" -ne 1 ]; then
    echo "Usage: $0 <directory>" >&2
    exit 1
fi

verify_dat() {
    _dat_file=$1
    _dat_min_bytes=$2

    if [ ! -f "$_dat_file" ]; then
        echo "Missing geo data file: $_dat_file" >&2
        exit 1
    fi

    _dat_size=$(wc -c < "$_dat_file" | tr -d ' ')
    if [ "$_dat_size" -lt "$_dat_min_bytes" ]; then
        echo "Geo data file too small: $_dat_file ($_dat_size bytes)" >&2
        exit 1
    fi

    # 下载失败时常见的是 HTML 错误页, 而不是 protobuf.
    _dat_prefix=$(dd if="$_dat_file" bs=15 count=1 2>/dev/null)
    case "$_dat_prefix" in
        '<'*|*'DOCTYPE'*|*'Gateway'*|*'html'*)
            echo "Geo data file looks like HTML, not protobuf: $_dat_file" >&2
            exit 1
            ;;
    esac

    _dat_first_byte=$(od -An -tu1 -N1 "$_dat_file" | tr -d ' ')
    if [ "$_dat_first_byte" != "10" ]; then
        echo "Geo data file is not protobuf: $_dat_file (first byte $_dat_first_byte)" >&2
        exit 1
    fi
}

_verify_dir=$1
verify_dat "$_verify_dir/geoip.dat" "$GEOIP_MIN_BYTES"
verify_dat "$_verify_dir/geoip-only-cn-private.dat" "$GEOIP_CN_MIN_BYTES"
verify_dat "$_verify_dir/geosite.dat" "$GEOSITE_MIN_BYTES"
