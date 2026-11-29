
# ReadMe

Boxes（电子盒子）— NC1020 / NC3000 Simulator for iOS, forked from: <https://github.com/rainyx/NC1020>

## 项目生成

Xcode 工程由 [XcodeGen](https://github.com/yonaskolb/XcodeGen) 的 `project.yml` 管理，
已不再使用 CocoaPods（MBProgressHUD 已作为本地源码放在 `Boxes/Utils/MBProgressHUD/`）。

```bash
brew install xcodegen          # 若尚未安装
xcodegen generate              # 重新生成 Boxes.xcodeproj
```

构建：

```bash
xcodebuild -workspace Boxes.xcworkspace -scheme Boxes \
  -configuration Debug -destination 'generic/platform=iOS Simulator' \
  CODE_SIGNING_ALLOWED=NO build
```

修改源文件列表 / build settings 请改 `project.yml` 后重新 generate，不要手改 pbxproj。

## App Store

App 已上架: <https://apps.apple.com/cn/app/id1402955344>

## 爱发电

<https://afdian.net/@lw0717>

## 在线反馈地址

<https://txc.qq.com/products/647515>

## 模拟器交流 QQ 群

292802001

## Screen Captures

![alt tag](https://raw.githubusercontent.com/rainyx/NC1020/master/pics/85A22575FFCC658B5690D8548FFF93B2.png)

-------------

![alt tag](https://raw.githubusercontent.com/rainyx/NC1020/master/pics/6520DA691ABCF4A83E28695248B24504.png)

-------------

![alt tag](https://raw.githubusercontent.com/rainyx/NC1020/master/pics/117D1F4423AC96726E1A5368396976A9.png)
