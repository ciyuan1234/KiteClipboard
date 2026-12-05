# KiteClipboard

KiteClipboard 是一个原生 macOS 剪贴板应用。可以从 Dock 打开历史窗口，也可以用底部快捷面板找回文本、链接和图片，整理多项文本并预览输出。

## 使用

1. 窗口右上角的齿轮或 `⌘,` 可以打开设置。在「隐私」开启自动记录，在「通用」设置外观、登录项和历史上限。
2. 按 `⌥⌘V` 打开面板。输入搜索词后按 `↓` 进入卡片列表，用 `←` / `→` 浏览。
3. 无选择时按 `Return` 复制当前卡片。文本及链接可按 `Space` 或卡片上的 `＋` 多选，按 `Return` 复制整理结果。拖动已选条目可换顺序，点击预览可直接编辑。编辑时用 `⌘Return` 复制结果。
4. 回到目标应用，按 `⌘V` 粘贴。

历史仅保存在本机，默认保留最近 300 项。可以在隐私设置中关闭自动记录、清空历史或按前台应用排除。系统可能在首次读取剪贴板时请求授权。

从网页复制图像，或将截图直接复制到剪贴板后，可在历史窗口的「图片」分类中预览，再复制回剪贴板。支持 PNG、TIFF 和 JPEG，单张上限 32 MB，历史图片共用 512 MB。Finder 里复制文件保留的是文件引用。

## 构建

运行环境为 macOS 14 或更新版本。构建需要 Xcode 或支持 Swift 5.10 及以上的命令行工具。

```sh
swift test
./scripts/package.sh
```

脚本为构建机器的架构生成 `dist/KiteClipboard.app` 和 DMG。本地构建默认使用临时签名。公开发布时设置 `KITE_SIGN_IDENTITY` 为 Developer ID Application 身份，并设置 `KITE_NOTARY_PROFILE` 为已在钥匙串配置的 `notarytool` 配置，再运行打包脚本。

修改原始图标后，可运行 `swift scripts/render-app-icon.swift Resources/AppIcon.png Resources/AppIcon.icns` 重新生成应用图标。
