#!/bin/sh
#
# 下载并校验 V2Ray 路由所需的 geo 数据文件.
#
# 上游 release/user-package.sh 使用不带 --fail 的 curl 拉取这些文件.
# HTTP 错误页也会被写成 .dat, 且 curl 仍返回 0, 坏文件会进入镜像和安装包.
# 本脚本改为自行下载, 并用 checksum, 体积, 文件头和 protobuf 标记拦住这类内容.
#
# 用法:
#   scripts/geodata.sh fetch  <目标目录>
#   scripts/geodata.sh verify <目标目录>
#
set -eu

GEOIP_DAT_URL="https://github.com/v2fly/geoip/raw/release/geoip.dat"
GEOIP_SUM_URL="https://github.com/v2fly/geoip/raw/release/geoip.dat.sha256sum"
GEOIP_CN_DAT_URL="https://github.com/v2fly/geoip/raw/release/geoip-only-cn-private.dat"
GEOIP_CN_SUM_URL="https://github.com/v2fly/geoip/raw/release/geoip-only-cn-private.dat.sha256sum"
GEOSITE_DAT_URL="https://github.com/v2fly/domain-list-community/raw/release/dlc.dat"
GEOSITE_SUM_URL="https://github.com/v2fly/domain-list-community/raw/release/dlc.dat.sha256sum"

# 正常文件远大于一份 HTML 错误页. 阈值取得比较宽, 只挡住明显损坏的内容.
GEOIP_MIN_BYTES=1000000
GEOIP_CN_MIN_BYTES=10000
GEOSITE_MIN_BYTES=100000

usage() {
    echo "Usage: $0 fetch|verify <directory>" >&2
    exit 1
}

sha256_of() {
    _sha_file=$1
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$_sha_file" | awk '{print $1}'
    else
        shasum -a 256 "$_sha_file" | awk '{print $1}'
    fi
}

download() {
    _download_url=$1
    _download_dest=$2
    # GitHub 偶发 HTTP/2 framing 错误; 固定 HTTP/1.1 并重试, 避免半截文件进入后续步骤.
    curl --http1.1 --fail --location --retry 5 --retry-all-errors --retry-delay 2 \
        --silent --show-error --output "$_download_dest" "$_download_url"
}

verify_checksum() {
    _checksum_file=$1
    _checksum_sumfile=$2
    _checksum_expected=$(awk 'NR == 1 { print $1 }' "$_checksum_sumfile")
    _checksum_actual=$(sha256_of "$_checksum_file")
    if [ -z "$_checksum_expected" ] || [ "$_checksum_expected" != "$_checksum_actual" ]; then
        echo "Checksum mismatch for $_checksum_file" >&2
        echo "  expected: ${_checksum_expected:-<empty>}" >&2
        echo "  actual:   $_checksum_actual" >&2
        exit 1
    fi
}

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

verify_dir() {
    _verify_dir=$1
    verify_dat "$_verify_dir/geoip.dat" "$GEOIP_MIN_BYTES"
    verify_dat "$_verify_dir/geoip-only-cn-private.dat" "$GEOIP_CN_MIN_BYTES"
    verify_dat "$_verify_dir/geosite.dat" "$GEOSITE_MIN_BYTES"
}

fetch_one() {
    _fetch_dat_url=$1
    _fetch_sum_url=$2
    _fetch_dest=$3
    _fetch_tmpdir=$4
    _fetch_dat_tmp="$_fetch_tmpdir/$(basename "$_fetch_dest")"
    _fetch_sum_tmp="$_fetch_dat_tmp.sha256sum"

    download "$_fetch_dat_url" "$_fetch_dat_tmp"
    download "$_fetch_sum_url" "$_fetch_sum_tmp"
    verify_checksum "$_fetch_dat_tmp" "$_fetch_sum_tmp"
    mv "$_fetch_dat_tmp" "$_fetch_dest"
}

fetch_dir() {
    _fetch_dir_dest=$1
    mkdir -p "$_fetch_dir_dest"
    _fetch_dir_tmp=$(mktemp -d)
    trap 'rm -rf "$_fetch_dir_tmp"' EXIT INT TERM

    fetch_one "$GEOIP_DAT_URL" "$GEOIP_SUM_URL" "$_fetch_dir_dest/geoip.dat" "$_fetch_dir_tmp"
    fetch_one "$GEOIP_CN_DAT_URL" "$GEOIP_CN_SUM_URL" "$_fetch_dir_dest/geoip-only-cn-private.dat" "$_fetch_dir_tmp"
    # 上游文件名是 dlc.dat, V2Ray 运行时读取的是 geosite.dat.
    fetch_one "$GEOSITE_DAT_URL" "$GEOSITE_SUM_URL" "$_fetch_dir_dest/geosite.dat" "$_fetch_dir_tmp"

    verify_dir "$_fetch_dir_dest"
}

if [ "$#" -ne 2 ]; then
    usage
fi

case "$1" in
    fetch)
        fetch_dir "$2"
        ;;
    verify)
        verify_dir "$2"
        ;;
    *)
        usage
        ;;
esac
