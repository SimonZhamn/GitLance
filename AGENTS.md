# 构建验证

在仓库根目录执行完整构建，包含工程配置的所有源文件。

```sh
xcodebuild -project GitLance.xcodeproj -scheme GitLance -configuration Debug \
  -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath /private/tmp/GitLance-full-build CODE_SIGNING_ALLOWED=NO build
```

- 如果日志中的 `sandbox-exec: sandbox_apply: Operation not permitted` 导致 SwiftUI 宏编译失败，在沙盒外重跑同一条构建命令。
- 如果怀疑构建缓存有问题，换用新的 DerivedData 路径重跑构建。

# 功能开发

- 尽可能优先使用官方原生 API 和组件。避免重复造轮子或引入不必要的自定义方案。仅当原生或已构建的方案无法充分满足需求时，才采用新的自定义实现。
- 对功能进行小修小补时，要注意保持抽象的良好，不要只是打补丁。
- 完成要求的修改并通过必要的构建验证后，不要进行过度测试。
- 编写自解释代码，而非依赖注释。采用清晰的命名、简单的结构和易读的逻辑。尽量减少注释，仅在代码本身无法清楚表达意图时添加注释。
- 如果测试涉及视觉效果或触控交互，应交由用户直接测试，而不是自行测试。
