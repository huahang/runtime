# runtime

带 V2Ray 和 Xray 的 Distroless 镜像. 构建在 Ubuntu 26.04 里完成: 系统自带的 Go 只负责引导出固定的 Go 1.27.5, V2Ray 和 Xray 都由这套从源码编译出来的工具链来编. 最终镜像基于 `gcr.io/distroless/static-debian13`.

## 镜像内容

| 组件 | 版本 | 路径 |
|------|------|------|
| V2Ray | 5.57.2 | `/opt/v2ray/v2ray` |
| Xray | 26.12.31 | `/opt/xray/xray` |

## 构建说明

- 构建环境会安装 `curl`, `file`, `git`, `golang`, `openssl`, `unzip`, `wget` 和 `zip`.
- 系统自带的 Go 先从源码引导出固定的 Go 1.27.5, 再用它编译 V2Ray v5.57.2 与 Xray v26.12.31.
- V2Ray 按固定的 Git tag 克隆, 由 `release/user-package.sh` 打包. 编译时设置 `CGO_ENABLED=0`, 并按 `amd64` 或 `arm64` 选择架构.
- Xray 按固定的 Git tag 克隆, 复刻上游 `release.yml` 流程以 `CGO_ENABLED=0` 静态编译, 拉取并校验 `XTLS/Xray-rules-dat` 的 `geoip-lite.dat` (保存为 `geoip.dat`) 与 `geosite.dat`, 打包成 `Xray-linux-64.zip` / `Xray-linux-arm64-v8a.zip` 并生成 `.dgst` 校验文件.
- 生成的 V2Ray tar 包与 Xray zip / dgst 文件留在 `artifacts` 目标中, 解压后的内容分别复制进最终 distroless 阶段的 `/opt/v2ray` 和 `/opt/xray`.
- 最终镜像以默认的 root 用户运行, 其中没有 Go 工具链, shell, 包管理器, 编译器, Git 和 init 进程.
- 镜像没有默认命令. 需要自己运行 `v2ray` 或 `xray`, 这时它会成为 PID 1.

## 拉取

镜像同时提供 `amd64` 和 `arm64`. Docker 会按宿主机架构自动选择.

```bash
docker pull ghcr.io/huahang/runtime:main
```

## 运行

```bash
docker run --rm ghcr.io/huahang/runtime:main v2ray version
docker run --rm ghcr.io/huahang/runtime:main xray version
```

## 在本地构建

```bash
# 本机架构
docker build -t runtime .

# 构建 amd64
docker buildx build --platform linux/amd64 -t runtime .

# 构建 arm64
docker buildx build --platform linux/arm64 -t runtime .
```

## 导出安装包

每次工作流运行都会把 V2Ray 和 Xray 安装包分成 `v2ray-amd64`, `v2ray-arm64`, `xray-amd64` 和 `xray-arm64` 四个 artifact 上传. 打 tag 的构建还会把这些包及 `.dgst` 校验文件附到对应的 GitHub Release. 本地可以这样导出:

```bash
docker buildx build \
  --platform linux/amd64 \
  --target artifacts \
  --output type=local,dest=dist .
```

## 自动构建与发布

GitHub Actions 会在下面两种情况构建运行时镜像和 V2Ray / Xray 安装包:

- 推送到 `main`
- 推送匹配 `v*` 的 tag

Pull Request 会触发构建, 并校验 geo 数据, `.dgst` 校验文件与路由配置, 但不会推送镜像.

`amd64` (`ubuntu-latest`) 和 `arm64` (`ubuntu-24.04-arm`) 在各自的 runner 上并行构建, 完成后合并成一份多架构镜像.
