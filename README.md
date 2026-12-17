# hok_tweak — SwiftNetworkExt

王者荣耀 12.1.10103 (iOS) 只读 ESP + 定位/WiFi 伪装 + 镜像隐藏。
适配 iPhone 16 Pro / iOS 27.0.1（无越狱、无 TrollStore → 改包自签）。

## 目录
- `Tweak.xm` — 全部源码
- `Makefile` / `control` — Theos 工程
- `.github/workflows/build.yml` — GitHub Actions macOS runner 云端编译
- `inject_ipa.py` — 把 dylib 注入砸壳 IPA 并重打包

## 编译（二选一）

### A. GitHub Actions（不用 Mac）
1. 在 GitHub 建一个仓库，把本目录推上去（main 分支）
2. Actions 会自动跑 `build-tweak`，跑完在 Artifacts 里下载 `SwiftNetworkExt`
3. 解压得到 `SwiftNetworkExt.dylib`

### B. 本机 Mac
```bash
# 一次性安装 Theos
bash -c "$(curl -fsSL https://raw.githubusercontent.com/theos/theos/master/bin/install-theos)"
cd hok_tweak
make package FINALPACKAGE=1
# 产物：.theos/obj/iphone/SwiftNetworkExt.dylib（或 .theos/obj/）
```

> 注：`SwiftNetworkExt_FILES` 编译产物是 dylib；如果 Theos 版本把 .xm 编成 tweak bundle，取 `.theos/obj/` 下的 `SwiftNetworkExt.dylib` 即可。

## 注入 IPA
```bash
python3 inject_ipa.py \
  /path/com.tencent.smoba_12.1.1.1-decrypted.ipa \
  SwiftNetworkExt.dylib \
  hok_signed.ipa
```
它会：
- 在 `UnityFramework` 的 load commands 里追加 `@executable_path/Frameworks/libSwiftNetworkExt.dylib`
- 把 dylib 放进 `Payload/smoba.app/Frameworks/`

## 自签安装（iOS 27.0.1，无越狱）
1. 电脑装 **Sideloadly**（或 AltStore）
2. 拖入 `hok_signed.ipa`，登你的 Apple ID，签名安装
3. 首次安装后：设置 → 通用 → VPN 与设备管理 → 信任开发者
4. 免费账号 **7 天过期**，到期前用 Sideloadly 重签覆盖（数据保留）
5. 免费账号限制：最多 3 个 App / 10 个 App ID；想多开可用 **LiveContainer**

## 开跑顺序
1. 先装小号，打人机/匹配试 20~30 局
2. 进对局后看屏幕有没有红框 + 血条
3. 没反应的话用 `idevicesyslog | grep SNE` 看 `[SNE]` 日志：
   - `il2cpp domain=... image_get_class=...`：导出没找到 → UnityFramework 符号被裁
   - `klass camSys=0x0 ... actor=0x...`：类没找到（类名/命名空间不同）
   - `camCache=0x0`：相机校验没过 → 打印值对一下

## 当前开关（Tweak.xm 顶部）
```objc
static BOOL  kEspEnabled   = YES;
static BOOL  kFakeLoc      = NO;   // 要改定位改 YES 并填 kFakeLat / kFakeLng
static BOOL  kFakeWifi     = NO;   // 要伪装 SSID/BSSID 改 YES
```

## 已知待补（下一步）
- 字符串 XOR 混淆（现在 `ActorLinker` / `CameraSystem` 等名还是明文）
- `monsterCamp` 敌我颜色（现在统一红色，跑通后按实测值分色）
- ACE( tersafe ) 的 `_dyld` hook 时机：如被检测到再补 hook tersafe 的 TssSDK 返回干净
- LiveContainer / 企业证书：`get-task-allow=false` 更稳
