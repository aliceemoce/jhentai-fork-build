# JHenTai（fork）

基于 [JHenTai](https://github.com/jiangtian616/JHenTai) 的 Flutter 客户端源码。

## 构建

使用 Flutter stable 构建：

```bash
flutter pub get
flutter build apk --release
flutter build windows --release
```

`cloud-build` 工作流在 GitHub Actions 中执行静态检查、测试以及 Android/Windows 发布构建。

## 许可

见 `LICENSE`。