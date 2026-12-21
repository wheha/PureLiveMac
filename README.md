# PureLiveMac

仅面向 macOS 的原生直播客户端。取流逻辑移植自 [liuchuancong/pure_live](https://github.com/liuchuancong/pure_live)，播放内核使用应用内的 libmpv。

## 第一版

- 平台：哔哩哔哩、斗鱼、虎牙、抖音
- 抖音未登录时，直播搜索接口会要求登录。搜索会按推荐、分区名称和分区房间匹配
- 功能：推荐、分区、搜索、关注、历史、播放
- 进入直播间后默认选择该房间当前可用的最高画质
- 顶栏可登录哔哩哔哩、斗鱼、虎牙、抖音。登录后取流带上会话，并选择该账号实际能拿到的最高画质
- 未登录时保持原来的可用画质，不会因此无法播放
- 不收集、不保存账号密码。登录会话保存在本机 Keychain
- 不提供软解/硬解开关。播放信息只显示实际使用的解码方式

最高画质和硬解可以同时成立：继续请求 Pure Live 使用的最高档和 FLV/HLS 地址，把同一地址和必要请求头交给 libmpv。直播缓存按低延迟设置，硬解优先 VideoToolbox。不会为了迁就系统播放器而改去更低的 HLS 画质。libmpv 无法启动时，FLV 回退到原来的硬解播放器，HLS 回退到 AVPlayer。本应用不嵌入完整 IINA。

## 构建

首次构建会通过 Swift Package Manager 下载 [MPVKit](https://github.com/mpvkit/MPVKit) 1.1.1 的预编译库。

```bash
xcodebuild -project PureLiveMac.xcodeproj -scheme PureLiveMac -configuration Debug -destination 'platform=macOS' -resolvePackageDependencies
xcodebuild -project PureLiveMac.xcodeproj -scheme PureLiveMac -configuration Debug -destination 'platform=macOS' build
```

许可声明见 `NOTICE` 和 `licenses/`。

直播内容版权归原平台所有。本项目只在本机请求平台接口并播放，不存储直播内容。
