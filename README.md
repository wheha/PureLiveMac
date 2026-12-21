# PureLiveMac

仅面向 macOS 的原生直播客户端。取流逻辑移植自 [liuchuancong/pure_live](https://github.com/liuchuancong/pure_live)，播放默认使用系统硬解。

## 第一版

- 平台：哔哩哔哩、斗鱼、虎牙、抖音
- 抖音未登录时，直播搜索接口会要求登录。搜索会按推荐、分区名称和分区房间匹配
- 功能：推荐、分区、搜索、关注、历史、播放
- 主窗口用来找房间，播放在单独窗口里进行
- 进入直播间后默认选择该房间当前可用的最高画质
- 可登录哔哩哔哩、斗鱼、虎牙、抖音。登录后取流带上会话，并选择该账号实际能拿到的最高画质
- 未登录时保持原来的可用画质，不会因此无法播放
- 不提供软解/硬解开关。观看界面不展示内部解码信息

最高画质和硬解可以同时成立：继续请求 Pure Live 使用的最高档和 FLV 线路，再用 macOS 的 VideoToolbox 解码。不会为了迁就系统播放器而改去更低的 HLS 画质。HLS 只作为同一画质的备用线路。

## 构建

```bash
xcodebuild -project PureLiveMac.xcodeproj -scheme PureLiveMac -configuration Debug -destination 'platform=macOS' build
```

直播内容版权归原平台所有。本项目只在本机请求平台接口并播放，不存储直播内容。
