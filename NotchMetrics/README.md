<p align="center">
  <img src="Resources/AppIcon.png" width="112" alt="Notch Metrics app icon">
</p>

<h1 align="center">Notch Metrics</h1>
<p align="center">把 Mac 刘海变成一块安静、有用的灵动岛。</p>
<p align="center">温度 · 网络 · Codex · 原生 SwiftUI · Apple Silicon</p>

<p align="center">
  <img src="docs/screenshots/activity-theme.png" width="100%" alt="Codex 动态主题：最近步骤、CPU 温度和额度">
</p>

Notch Metrics 是 Glass Metrics 的独立灵动岛原型。悬停在 MacBook 刘海附近时，一块完整的黑色矩形从屏幕顶边展开，内容避开摄像头区域，刘海自然融入黑底。它使用 Swift、SwiftUI 与 AppKit 编写，不依赖 Electron，也不需要常驻后台服务。

## 四种主题

每种主题都围绕一个用途设计。面板右上角的按钮轮换已启用主题；在设置中可以隐藏暂时不用的主题。

<table>
  <tr>
    <td align="center"><b>Codex 动态</b><br><img src="docs/screenshots/activity-theme.png" width="100%" alt="Codex 动态主题"></td>
    <td align="center"><b>Signal 网络走势</b><br><img src="docs/screenshots/signal-theme.png" width="100%" alt="Signal 主题"></td>
  </tr>
  <tr>
    <td align="center"><b>经典监控</b><br><img src="docs/screenshots/classic-theme.png" width="100%" alt="经典主题"></td>
    <td align="center"><b>额度弧线</b><br><img src="docs/screenshots/orbit-theme.png" width="100%" alt="额度弧线主题"></td>
  </tr>
</table>

| 主题 | 展示内容 |
| --- | --- |
| **Codex 动态** | 最近工具动作标签、近几步轨迹、本轮工具调用数、等待/完成状态、温度与额度 |
| **Signal 网络走势** | 最近网速曲线、当前下载/上传、温度与额度 |
| **经典监控** | CPU 温度、实时网速和 5 小时/每周额度 |
| **额度弧线** | 嵌套额度弧线、温度和网速 |

### Codex 动态的数据边界

Codex Hooks 会在工具动作及任务状态变化时触发。Notch Metrics 只读取事件类型和工具名称，将它们归纳为“读取”“修改”“命令”“搜索”等类别；显示最近四个类别、当轮工具调用次数、并行代理启停，以及等待批准/输入、完成或中断状态。

它不会读取或保存提示词、命令参数、文件路径、工具输出、转录或助手回复正文。Hooks 不提供正在生成中的自然语言进度流，所以主题展示的是可验证的动作与状态，而不是猜测出的任务摘要。状态保存在本机应用支持目录，不上传。

## 轻量与隐私

- 温度、网络与 Codex 额度分别采样；默认间隔为 5 秒、1 秒和 2 分钟。
- Signal 曲线复用现有网速采样。任务动态主题暂停网络采样。
- Codex 动态由事件触发并通过文件变更监听更新，没有后台轮询或额外网络连接。
- 网络监控只读取字节计数，不读取或显示 IP 地址。
- Codex 额度使用本机官方 CLI 的登录状态；Notch Metrics 不保存密码或 OAuth 凭据。
- hook 状态文件目录仅当前用户可读写；只写入安全标签和粗粒度状态。

## 安装与运行

**要求：** Apple Silicon Mac、macOS 15 或更新版本，以及 Xcode 26 或包含相应 macOS SDK 的开发工具。macOS 26+ 使用原生 Liquid Glass；较早版本使用系统材质。需要带刘海的 Mac 才能获得完整的融合效果。

```sh
git clone https://github.com/icecat897/glass-metrics.git
cd glass-metrics/NotchMetrics
./build.sh
open ./NotchMetrics.app
```

也可以直接下载仓库源码后在 `NotchMetrics` 目录构建。构建仅使用系统工具，不安装第三方依赖。产物为 Apple Silicon 原生应用，采用本地 ad-hoc 签名；目前不是经过 Developer ID 签名和公证的安装包。

将应用放到 `~/Applications` 或 `/Applications` 后，可通过 Spotlight 搜索 **Notch Metrics**。首次启动若 macOS 提示无法验证开发者，可在“系统设置 → 隐私与安全性”确认后打开。

## 使用

- 悬停在刘海区域展开，移开指针后收起。
- 点击 **主题** 轮换启用的主题；点击图钉固定面板。
- 右键面板可刷新 Codex 额度、打开设置或退出。
- 设置页可切换主题、分别调整采样间隔、配置 Codex CLI 路径和活动 hook。

### Codex 额度

额度查询复用本机 Codex CLI 的 ChatGPT 登录状态。CLI 未安装或未登录时，先在终端执行：

```sh
codex --version
codex login
```

打开 **设置 → Codex 任务动态** 启用 hook，并到 Codex 的 `/hooks` 页面审阅和信任 Notch Metrics 的 hook。安装新版本后，点击“更新到应用内 hook”以加入会话及并行代理事件。额度轮询与活动 hook 是两个独立功能；不启用 hook 仍可查询额度。

## 隐私与开源致谢

Notch Metrics 不包含 Atoll 的源码、素材或运行时。项目参考并感谢：

- [exelban/stats](https://github.com/exelban/stats)：Apple Silicon 温度传感器与 SMC 键参考，MIT License。
- [Javis603/token-monitor](https://github.com/Javis603/token-monitor)：Codex 限额监控思路；本项目独立实现原生客户端。
- [fermion-star/apple_sensors](https://github.com/fermion-star/apple_sensors) 与 [freedomtan/sensors](https://github.com/freedomtan/sensors)：HID 温度 API 参考，BSD 3-Clause。
- [beltex/SMCKit](https://github.com/beltex/SMCKit)：SMC 接口参考阅读。
- [openai/codex](https://github.com/openai/codex) 与 [App Server 文档](https://learn.chatgpt.com/docs/app-server)：账户限额和官方登录协议参考。

许可与署名详见仓库中的 [MIT License](../LICENSE) 和 [第三方致谢](../THIRD_PARTY_NOTICES.md)。本项目与 Apple、OpenAI 及上述项目没有官方隶属关系。

## 开发记录

- [刘海与灵动岛几何约束](DESIGN_NOTES.md)
- [Codex 状态验证报告](Prototypes/VALIDATION.md)
- [开发与排障记录](DEVELOPMENT_NOTES.md)
