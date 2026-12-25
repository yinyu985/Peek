<p align="center"><img src="app/Resources/AppIcon-1024.png" width="80" alt=""></p>

<h1 align="center">Peek</h1>

<p align="center">
  <strong>把常用窗口藏在 Mac 屏幕边缘。</strong><br>
  鼠标移到边缘，窗口就展开；移开，窗口自动收起。<br>
  也可以用快捷键，按一下调出窗口，再按一下收起。
</p>

<p align="center">
  <strong><a href="https://github.com/yinyu985/Peek/releases/latest">下载 macOS 版</a></strong> ·
  <a href="#安装">安装</a> ·
  <a href="#常用操作">常用操作</a> ·
  <a href="#个性化设置">个性化设置</a> ·
  <a href="https://the-peek.pages.dev/">官网</a> ·
  <a href="https://github.com/yinyu985/Peek/issues">反馈问题</a> ·
  <a href="#支持项目">支持项目</a><br>
  <a href="README.md">简体中文</a> / <a href="README.en.md">English</a>
</p>

<p align="center">
  <a href="docs/images/peek.webp"><img src="docs/images/peek.webp" width="760" alt="先将鼠标移到屏幕边缘唤回备忘录，窗口收起后再用快捷键唤回"></a><br>
  <em>鼠标悬停或按快捷键，都能唤回窗口。</em>
</p>

## 常用操作

**第一次用，先试试备忘录。** 打开备忘录，在 Peek 的「应用」页点「新增应用」，选择「备忘录」。

默认情况下，把鼠标移进备忘录再移出来，窗口就会收起，只在屏幕边缘露出一条窄边。鼠标移到窄边上，窗口就回来了。

想同时用快捷键？把「触发方式」改成「两者皆可」，录入一个快捷键。以后用鼠标或键盘都能调出备忘录。

### 查资料、记灵感，不用来回找窗口

写文章时，把文稿留在屏幕中间，另外三个窗口可以这样安排：

- **随手记笔记。** 写到一半有了新想法，按快捷键调出备忘录，记完再按一次收起。
- **查资料。** 鼠标移到左边缘，展开 Safari 核对数字。移回文稿，网页自动收起。
- **底部看待办。** 鼠标移到底边，勾掉提醒事项里刚做完的任务，移开就收起。

<p align="center">
  <a href="docs/images/applications.png"><img src="docs/images/applications.png" width="600" alt="应用页示例：备忘录在右侧，触发方式为两者皆可；Safari 在左侧，提醒事项在底部"></a><br>
  <em>示例：在右边缘悬停或按 ⌃⌥N，都能唤回备忘录。首次打开时列表为空。</em>
</p>

关闭 Peek 设置窗口后，悬停和快捷键仍然有效。也可以从菜单栏的 Peek 菜单调出窗口。

### 同一条边，也能放下好几个窗口

把聊天窗口放在右上方，日历放在右下方。鼠标停在右边缘靠上的位置，展开的就是聊天窗口。即使两个窗口有重叠，一次悬停也只展开一个。

## 个性化设置

### 按自己的习惯调整窗口

- **经常误触？** 在「收放」里调长「停留后展开」。如果只是想让窗口滑得慢一点，调的是「展开时长」。
- **想多留一点窗口在屏幕上？** 调大「露出宽度」。左、右和底部共用这个值。窗口本身的大小直接拖动调整，Peek 会记住。
- **不想切到其他桌面？** 在「通用」里关闭「允许切换桌面」。窗口在别的桌面时，Peek 就不会带你切过去。

### 还可以从屏幕顶部唤回

想让窗口完全藏起来，在「通用」里打开「顶部收放（实验）」，再回到「应用」把隐藏位置选为「顶部」。这个功能默认关闭。

只收起一个窗口，选「最小化窗口」；要让同一应用的所有窗口一起消失，选「隐藏整个应用」。召回时，把鼠标移到窗口原来所在的那段顶边，或按设好的快捷键。

| [收放 · 默认参数](docs/images/behavior.png) | [通用 · 顶部收放示例](docs/images/general.png) |
| :---: | :---: |
| <a href="docs/images/behavior.png"><img src="docs/images/behavior.png" width="520" alt="收放页：分别调整停留和离开延迟、展开和收起时长"></a> | <a href="docs/images/general.png"><img src="docs/images/general.png" width="520" alt="通用页：打开顶部收放后，在下方选择收起方式"></a> |

## 安装

适用于搭载 **Apple 芯片** 的 Mac，需 **macOS 13 及以上版本**。

1. 从[最新版发布页](https://github.com/yinyu985/Peek/releases/latest)下载 `Peek-版本号-arm64-self-signed.dmg`。
2. 打开 DMG，把 `Peek.app` 拖进「应用程序」文件夹，再从那里打开 Peek。
3. 首次打开时，在「系统设置 → 隐私与安全性 → 辅助功能」中启用 Peek，让它能移动窗口并切换焦点。也可以在 Peek 的「通用」页点「授权」或「查看」，直接打开这项设置。

**如果 macOS 阻止打开：** 当前自签名版本尚未经过 Apple 公证。请先核实安装包来自上面的项目发布页。确认信任后，在「系统设置 → 隐私与安全性」中找到 Peek，点击「仍要打开」。

## 支持项目

如果 Peek 让你切换窗口更顺手，欢迎用微信或支付宝请我喝杯咖啡。

<p align="center">
  <img src="docs/images/support.png" width="440" alt="微信支付与支付宝收款码">
</p>
