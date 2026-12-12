# 官网

Cloudflare Pages 静态站点，线上地址 https://the-peek.pages.dev 。

- 站点使用 `index.html`、`style.css` 和 `demo.js`，没有构建步骤。从仓库根目录运行 `python3 -m http.server 48381 --bind 127.0.0.1 --directory site`，访问 http://127.0.0.1:48381/ 即可预览。
- 部署配置在仓库根目录的 `wrangler.jsonc`：项目名 `the-peek`，输出目录 `./site`。
- 项目名带 `the-` 是因为 `peek.pages.dev` 已被他人占用。
- Cloudflare 侧使用 Git 集成：推送 `main` 分支即自动部署。Dashboard 中构建命令留空，输出目录填 `site`。
- `assets/` 中的截图复制自 `docs/images/`，图标由 `app/Resources/AppIcon-1024.png` 缩到 128 像素。改界面后重新复制。
- 演示桌面使用 macOS 27 的金门大桥日落壁纸，来自 [OS X Daily](https://osxdaily.com/2026/07/07/download-all-4-macos-golden-gate-27-default-wallpapers/)。`assets/golden-gate.jpg` 为 [原图](https://cdn.osxdaily.com/wp-content/uploads/2026/07/macos-27-golden-gate-wallpaper-light.jpeg) 的 2000 像素宽版本。
- 菜单栏中的 `assets/menu-icon.png` 来自 `app/Resources/MenuBarIcon-64.png`。程序坞和桌面使用的图标位于 `assets/desktop/`，从本机 macOS 15.8.3 的应用及系统资源中导出。
- 首屏由 CSS 播放收放动画，`demo.js` 负责轮换方向。左侧使用示例快捷键 ⌃⌥N，另外三段演示鼠标悬停。开启“减少动态效果”后显示静态桌面。

需要手动部署时：

```sh
npx wrangler pages deploy site --project-name the-peek
```
