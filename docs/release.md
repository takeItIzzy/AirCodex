# 构建与发布

## 本地构建

```bash
swift test -j 1
./scripts/build-app.sh release
./scripts/package-dmg.sh
```

`build-app.sh` 分别编译 arm64 与 x86_64，再用 `lipo` 组装 Universal 2 `.app`；随后嵌入 Sparkle framework，添加 Frameworks rpath，清理扩展属性，使用 Hardened Runtime 进行 ad-hoc 签名并严格校验。由于 ad-hoc 签名没有 Team ID，本地包只在主 App 上使用 `disable-library-validation` entitlement，以允许载入官方签名的 Sparkle；正式 Developer ID 构建不会携带这个 entitlement，而是用同一个发布证书依次签署 Sparkle 与主 App。

`package-dmg.sh` 在文件提供器目录之外的临时位置封装镜像，并对 DMG 内部 App 再次严格验签，避免 Finder/iCloud 扩展属性污染嵌套的 Sparkle XPC。这个包适合本机验证，不是可公开分发的公证版本。

Sparkle 仅在同时提供 HTTPS appcast 和 EdDSA 公钥时启动：

```bash
AIRCODEX_APPCAST_URL="https://updates.example.com/aircodex/appcast.xml" \
AIRCODEX_SPARKLE_PUBLIC_KEY="<base64-ed25519-public-key>" \
./scripts/build-app.sh release
```

## Developer ID 与公证

先把 notarytool 凭证保存到钥匙串：

```bash
xcrun notarytool store-credentials AirCodexNotary \
  --apple-id "developer@example.com" \
  --team-id "TEAMID" \
  --password "app-specific-password"
```

然后执行：

```bash
DEVELOPER_ID_APPLICATION="Developer ID Application: Example (TEAMID)" \
NOTARY_PROFILE="AirCodexNotary" \
./scripts/sign-and-notarize.sh build/AirCodex.app
```

脚本依次执行 Developer ID 深度签名、Hardened Runtime、安全时间戳、本地 Gatekeeper 评估、ZIP 提交、公证等待、票据装订和验证。正式发布前还应使用 Sparkle 的 `sign_update` 给更新归档签名并生成 appcast。

## 不能提交到源码库的内容

- Developer ID 私钥或导出的 `.p12`；
- Apple ID App-specific password；
- notarytool 明文凭证；
- Sparkle EdDSA 私钥；
- 真实更新服务器的写入凭证。

## 版本提升

每次发布同步提升 `Config/Info.plist` 的 `CFBundleShortVersionString` 与单调递增的 `CFBundleVersion`。发布候选必须重新完成 `docs/acceptance-checklist.md`，特别是 Direct Bridge 能力探测、不兼容提示和全程无 popover 验证；不建立 Codex 版本白名单。
