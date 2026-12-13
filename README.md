<h1 align="center">
  <img src="app/Resources/AppIcon-1024.png" width="76" alt=""><br>
  Peek
</h1>

<p align="center">
  <strong>把常用窗口藏在 Mac 屏幕边缘。</strong><br>
  鼠标移到边缘展开，移开自动收起。也可以按快捷键收放窗口。
</p>

<p align="center">
  <strong><a href="https://github.com/yinyu985/Peek/releases/latest">下载 macOS 版</a></strong> ·
  <a href="https://github.com/yinyu985/Peek/issues">反馈问题</a><br>
  <a href="README.md">简体中文</a> / <a href="README.en.md">English</a>
</p>

<p align="center">
  <img src="docs/images/peek.webp" width="720" alt="备忘录在右侧随鼠标收放，再用快捷键从左侧唤回">
</p>

## 查资料、记灵感，不用来回找窗口

写文稿时，想核对网页上的数字，或是记下刚冒出来的想法？把常用的窗口放在顺手的位置，用完就能接着写。

| 应用 | 收放示例 |
| --- | --- |
| Safari | 鼠标移到右边查资料，移回文稿，网页自动收起。 |
| 备忘录 | 按快捷键从左边调出笔记，记完再按一次收起。 |
| 提醒事项 | 鼠标移到底边，勾掉刚完成的任务，移开就收起。 |

每个应用都能单独选触发方式。你可以只用悬停、只用快捷键，或两种都开。也可以从 Peek 菜单直接调出窗口。关闭设置窗口后，悬停和快捷键仍然有效。

<p align="center">
  <a href="docs/images/applications.png"><img src="docs/images/applications.png" width="600" alt="Peek 应用页，分别设置隐藏位置、触发方式和快捷键"></a><br>
  <em>示例配置。首次打开时列表为空，快捷键由你指定。</em>
</p>

## 同一条边，也能放下好几个窗口

把聊天窗口放在右上方，日历放在右下方。鼠标移到右边靠上的位置，只有聊天窗口展开，日历留在原处。即使两个窗口的范围重叠，一次悬停也只展开一个。

## 按自己的习惯调整窗口

- **记住窗口大小。** 把日历拉宽，下一次展开还是这么宽。临时把它拖到屏幕中间，也不会改掉你选好的收放方向。
- **调节收放速度。** 默认一碰就开。怕误触，可以让鼠标停一会儿再展开。想要滑动效果，还能分别调整展开和收起的时长。
- **跨桌面唤回。** 窗口在另一个桌面时，Peek 可以切过去找它。希望留在当前桌面，也可以关闭这个选项。

## 还可以从屏幕顶部唤回

左、右、底边收起时会留下一小条窗口，宽度由你决定。**顶部收放**则可以把窗口完全收起来，鼠标移到顶部对应的位置，或者按快捷键，就能让它回来。

这是默认关闭的实验功能。你可以只最小化一个窗口，也可以把同一个应用的所有窗口一起隐藏。

<p align="center">
  <a href="docs/images/behavior.png"><img src="docs/images/behavior.png" width="48%" alt="收放页，调整露出宽度、触发延迟和动画时长"></a>
  <a href="docs/images/general.png"><img src="docs/images/general.png" width="48%" alt="通用页，开启顶部收放和桌面切换的示例"></a><br>
  <em>左图为默认收放参数，右图演示开启顶部收放后的选项。</em>
</p>

## 安装

适用于 **Apple 芯片 Mac，需 macOS 13 或更高版本**。

1. 在[最新版发布页](https://github.com/yinyu985/Peek/releases/latest)下载 `Peek-版本号-arm64-self-signed.dmg`。
2. 双击打开 DMG，把 `Peek.app` 拖到旁边的「应用程序」文件夹，再从「应用程序」中打开。
3. 首次打开时，按系统提示在「隐私与安全性 → 辅助功能」中启用 Peek，让它能移动和聚焦窗口。也可以在 Peek「通用」页点击「授权」或「查看」。

当前自签名版本尚未经过 Apple 公证。如果 macOS 阻止打开，请先核实安装包来自项目发布页。确认信任后，在「系统设置 → 隐私与安全性」中找到 Peek，点击「仍要打开」。
