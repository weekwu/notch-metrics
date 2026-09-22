# Notch Metrics

Glass Metrics 的独立灵动岛实验版。悬停在 MacBook 刘海附近时，黑色面板从刘海两侧展开；移开指针后收起。CPU 温度、上下行网速和 Codex 5 小时及每周剩余额度继续使用原项目的数据采样逻辑。

## 使用

在 `NotchMetrics` 目录运行：

```sh
./build.sh
open ./NotchMetrics.app
```

支持 Apple Silicon、macOS 15 或更新版本。需要本机有带刘海的显示屏才能获得预期的视觉效果。无刘海屏幕会使用顶部中央作为悬停区域。

- 悬停在刘海处展开；移开后自动收起。
- 点击展开面板可暂时固定；再次点击取消固定。
- 右键展开面板可刷新 Codex、打开设置或退出。
- Codex 使用本机官方 CLI 的登录状态；如需登录，可先在终端运行 `codex login`。
- 设置中可以分别调整三项数据的刷新间隔，或指定 Codex CLI 的路径。

应用平时只保留一个透明悬停区域。展开动画仅在状态变化时运行，采样间隔与动画帧率无关。

## 代码与许可

此应用的数据采样代码来自同仓库的 Glass Metrics，独立编写了窗口、刘海形状和过渡。没有包含 Atoll 的源码、动画素材或其他资源。仓库的 [MIT 许可](../LICENSE) 和 [第三方致谢](../THIRD_PARTY_NOTICES.md) 同样适用。
