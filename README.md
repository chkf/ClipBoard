# Clipboard

iOS 26 及以上版本的本地剪贴板键盘。在输入框里切到 Clipboard，可以保存当前剪贴板、按分类浏览历史、回填文本或取回图片。

## 安装

1. 在发布页下载 `Clipboard-版本-local.ipa`，用全能签重签整个 IPA，保留键盘扩展。用自己的 Apple ID 安装时，也可以在 SideStore 导入并保留扩展。[下载 Clipboard](https://github.com/chkf/ClipBoard/releases/latest) · [SideStore 安装指南](https://docs.sidestore.io/)
2. 在 iPhone「设置」→「通用」→「键盘」→「键盘」中添加 Clipboard，再打开「允许完全访问」。系统询问是否允许粘贴时选「允许粘贴」。
3. 复制一段文字，在备忘录等 App 的输入框里长按地球键切到 Clipboard，点记录即可插入。

## 键盘

- 左右滑动顶部分类栏，点右侧箭头可展开双列圆角卡片。蓝色勾表示当前分类，点选卡片即可回到该分类的历史。使用辅助功能大字号时卡片排成一列。主 App 的「分类管理」可新建、改名和删除分类。全能签本地版保存分类时，在键盘上点「应用分类更改」。
- 历史占满分类栏下方。点整行可插入完整文字，点图片可取回原图。右滑置顶，左滑后点「归类」或「删除」。
- 长按分类名可撤销本次键盘里的归类、置顶、删除或整批清空。选「清空普通记录」并确认后会移除「普通」中未置顶的记录。切走或收起键盘时结束本次撤销。
- 使用系统地球切换输入法，按键音跟随 iOS 设置。[苹果的键盘切换接口](https://developer.apple.com/documentation/uikit/uiinputviewcontroller/handleinputmodelist%28from%3Awith%3A%29)
- 「普通」中未置顶的记录默认保留最近 72 小时，从最后一次复制算起。再次复制会重新计时。键盘可写时自动清理过期记录、原图和缩略图。置顶和已归类的记录长期保留。
- 主 App 右上角齿轮可选 3、7、15、30 或 90 天，也可调整按键触感、插入后是否切换输入法和键盘高度。
- 切到 Clipboard 时，键盘会保存当前可读取的剪贴板内容。键盘收起期间多次复制，再打开时通常只能取到最后一条。历史保存在手机上。

## 从旧版更新

沿用原签名标识、原包类型覆盖安装，键盘会继续使用原有的数据库。从 1.3.1 或更早版本升级，原来的保留期限会一次性改为 3 天。第一次可写时就会清理已满 72 小时的普通未置顶记录。需要长期保存的旧内容可以在升级前置顶或归类。升级后在齿轮里另选的天数会保留。

无共享组版用 `-local.ipa`。原来使用共享组或 SideStore 共享组版的用户可继续用 `-resign.ipa`。如果 1.2.0 试用版主 App 显示还有待存记录，更新前可先用旧版的「存入键盘」。如需保留只在 1.0.4 主 App 中的记录，更新前可在旧版完成最后一次同步。

| 签名组件 | 默认标识 |
| --- | --- |
| 主 App | `net.chkf.Clipboard` |
| 键盘扩展 | `net.chkf.Clipboard.keyboard` |
| 共享组版的 App Group | `group.net.chkf.Clipboard` |

## 构建与验证

在安装 Xcode 26、XcodeGen 和 iOS 26 模拟器的 Mac 上执行以下命令。

```sh
xcodegen generate
bash scripts/test-ios.sh
bash scripts/package-ipa.sh 1.4.1
```

真机 IPA 和 SHA-256 校验文件位于 `build/release/`。GitHub Actions 会在无共享组和有共享组的模拟器上测试真实键盘、主 App 和独立宿主，验证两个包中主 App 与扩展的签名。从 main 手动运行 iOS 工作流并勾选 publish 即可在检查通过后发布。
