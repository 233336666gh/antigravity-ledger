# Antigravity 账本

适用于 Apple 芯片 Mac（macOS 15 及以上）的原生 Swift 账本工具，用于只读统计本机 `~/.gemini/antigravity` 中的对话 Token 用量与估算费用。

> 非 Google 官方产品。默认按全球标准 API 价格估算，非实际订阅扣费。

## 目录结构

- `work/Source/` — 应用源码（Swift）
- `work/Icon.swift`、`work/Ledger.icns`、`work/Ledger.iconset/` — 应用图标与生成脚本
- `work/Info.plist` — 应用包信息（当前版本 `1.5.1`，build `15`）
- `work/official.json` — 官方 `agy` CLI（1.6.1）的下载地址与 SHA-512 校验值
- `work/compile.sh` — 编译 `Ledger` 可执行文件
- `work/package.sh` — 打包并本地签名 `../outputs/Antigravity 账本.app`
- `work/release.sh` — 生成可分发的 `../outputs/Antigravity-Ledger-Mac.zip`
- `work/update-zip.sh` — 生成用于应用内一键更新的轻量包 `../outputs/Antigravity-Ledger-Update-Mac.zip`（不含 `agy` 和私有配置）
- `.github/workflows/release.yml` — 推送 `v*` 标签后自动测试、构建轻量更新包并发布 GitHub Release
- `sync-server/` — Vercel 极简双人云同步接口（Runtime Cache + 私有 Blob，香港节点 `hkg1`，仅存储 4 项美元金额与更新时间）
- `work/test.sh`、`work/Tests.swift` — 测试脚本与用例
- `work/使用说明.txt` — 用户使用说明

## 本地构建

1. 根据 [work/official.json](work/official.json) 下载官方 `agy`（`darwin-arm`），校验 SHA-512 后解压到 `work/agy` 并确保可执行（大文件未纳入 Git 仓库）。
2. 编译并打包：

```bash
cd work
./compile.sh
./package.sh
./release.sh
```

> 可选：如需在本地打包的 `.app` 中内置一键加入 iCloud 共享链接（不提交到 Git），在 `work/share-link.local` 写入一行 `https://` 共享链接后再执行 `./package.sh` 和 `./release.sh`。

## 运行测试

```bash
cd work
./test.sh
```
