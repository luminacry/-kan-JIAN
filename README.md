<div align="center">
  <a href="https://github.com/luminacry/-kan-JIAN">
    <img src="docs/images/icon.png" alt="栞间" width="108" height="108">
  </a>
  <h2 align="center">栞间</h2>
  <p>拷贝漫画与轻小说文库的第三方阅读器，Android / iOS</p>
</div>

<p align="center">
  <a href="https://github.com/luminacry/-kan-JIAN/releases/latest"><img alt="Release" src="https://img.shields.io/github/v/release/luminacry/-kan-JIAN?label=release&color=17181c"></a>
  <img alt="Downloads" src="https://img.shields.io/github/downloads/luminacry/-kan-JIAN/total.svg?color=17181c">
  <img alt="Flutter" src="https://img.shields.io/badge/Flutter-3.47-17181c?logo=flutter&logoColor=white">
  <img alt="Android" src="https://img.shields.io/badge/Android-7.0%2B-17181c?logo=android&logoColor=white">
  <img alt="iOS" src="https://img.shields.io/badge/iOS-26%2B-17181c?logo=apple&logoColor=white">
  <img alt="License" src="https://img.shields.io/badge/license-Apache--2.0-17181c">
</p>

<table>
  <tr>
    <td align="center" width="20%"><img src="docs/images/shot-shelf.png" width="200" alt="书架"></td>
    <td align="center" width="20%"><img src="docs/images/shot-discover.png" width="200" alt="发现"></td>
    <td align="center" width="20%"><img src="docs/images/shot-detail.png" width="200" alt="作品详情"></td>
    <td align="center" width="20%"><img src="docs/images/shot-reader.png" width="200" alt="漫画阅读器"></td>
    <td align="center" width="20%"><img src="docs/images/shot-novel.png" width="200" alt="轻小说"></td>
  </tr>
  <tr>
    <td align="center"><sub>书架</sub></td>
    <td align="center"><sub>发现</sub></td>
    <td align="center"><sub>作品详情</sub></td>
    <td align="center"><sub>漫画阅读器</sub></td>
    <td align="center"><sub>轻小说</sub></td>
  </tr>
</table>

## 功能

- **书架**：继续阅读、更新提醒，按连载状态筛选，按阅读或更新时间排序
- **发现**：题材筛选、今日更新、日 / 周 / 月 / 总排行
- **搜索**：作品名与作者一起搜、关键词高亮，可切到轻小说搜索
- **作品详情**：多分组章节、按百话分段，一键回到在读那一话
- **漫画离线下载**：登录拷贝漫画账号后，在详情页选话下载，在「我的 → 离线下载」管理任务。支持断点续传，退出登录后任务暂停，已下载章节仍可离线阅读。
- **漫画阅读器**：单页 / 条漫、左右翻页方向、双击缩放、省流画质、页面亮度，话末接下一话
- **轻小说**：接入 Wenku8，登录与书架同步、分卷目录、正文带插图、左右翻页或整章滚动、书签
- **滚动边缘模糊**：顶部状态栏与底部胶囊上方渐变过渡，跟随系统「减少透明度」自动降级
- **线路自动选择**：多条源站线路启动测速、断线自动切换，可固定线路或填自建中转
- **应用内更新**：检查本仓库 Releases，应用内下载安装，支持镜像加速

反馈请加 Q 群：`1104352977`

## 下载

到 [Releases](https://github.com/luminacry/-kan-JIAN/releases) 下载：

| 文件 | 说明 |
| --- | --- |
| `kanjian-X.Y.Z.apk` | 通用包，任何机型都能装 |
| `kanjian-X.Y.Z-arm64-v8a.apk` | 近年手机，体积最小 |
| `kanjian-X.Y.Z-armeabi-v7a.apk` | 老机型 |
| `kanjian-X.Y.Z-x86_64.apk` | 模拟器 |
| `kanjian-vX.Y.Z-unsigned.ipa` | iOS 26+，需自行签名 |

- Android 7.0 及以上。推荐通用包；若已安装架构包，更新时优先选择同架构版本。同一版本的架构包不能直接换成通用包。
- iOS 安装包未签名，用 Sideloadly、AltStore 等以自己的 Apple ID 签名安装；由 CI 构建后附到 Release。
- 每个 Release 附 `checksums.txt`，可核对安装包 SHA-256。

## 构建

需要 Flutter 3.47 及以上。

在 GitHub Actions 手动运行 `iOS IPA`，选择 `dev` 且留空 `release_tag`，可生成独立的「栞间测试版」（`com.pastemangax.reader.diagnostics`）。「我的 → 阅读性能」仅在诊断构建中出现，统计本次运行的阅读帧、加载与存储开销，可手动复制报告。存储提交计时截至插件返回，不代表物理磁盘耗时。

```bash
flutter pub get
flutter run
flutter test
flutter build apk --release                    # 通用包
flutter build apk --release --split-per-abi    # 按架构拆分
```

正式版签名读 `android/key.properties`（不在仓库里），缺失时用 debug 签名。

在模拟器里调试（AVD + `flutter run`，参数见脚本头部）：

```powershell
powershell -ExecutionPolicy Bypass -File tool\run_avd.ps1
```

iOS 包由 GitHub Actions 在 macOS 上构建（`.github/workflows/ios-ipa.yml`），也可本机 `flutter build ios --release --no-codesign`。

发新版本：改 `pubspec.yaml` 的 `version`，建 `vX.Y.Z` 的 Release 并附上 APK，工作流会把 IPA 附到同一个 Release。

### Android 平板与分屏

在 Android Studio → Device Manager 中选择 **Pixel Tablet**，使用与手机相同的 Android 系统镜像即可。可用 Android 17 / API 37、2560 × 1600、320 dpi 复现。多台设备同时连接时，先用 `adb devices -l` 确认模拟器编号，再将下例中的 `emulator-5582` 替换为实际编号，安装独立测试版：

```bash
flutter build apk --release --dart-define=READER_DIAGNOSTICS=true
adb -s emulator-5582 install -r build/app/outputs/flutter-apk/app-release.apk
```

Android 显示屏短边达到 600dp 时跟随系统旋转；页面按**当前窗口**而非设备型号排版。可与系统设置分屏，拖动分隔条并旋转设备检查：

| 可用宽度示例 | 书架、题材、最近更新 | 作品详情与排行 |
| --- | --- | --- |
| 417dp | 3 列 | 单栏 |
| 635dp / 800dp | 4 / 5 列 | 单栏 |
| 840dp / 1280dp | 5 / 8 列 | 简介与目录分栏，排行双列 |

检查缩窗后搜索输入、章节排序和阅读位置是否保留。漫画纵向「自动」居中限宽 840dp，「适应宽度」仍可铺满；小说正文限宽 700dp，两侧留白仍可点按翻页。

## 声明

栞间不内置账号，不绕过付费与会员限制，仅支持下载允许离线阅读的未受限章节。作品内容来自第三方源站，版权归原作者及权利人所有。本项目为 [Apache-2.0](LICENSE)。
