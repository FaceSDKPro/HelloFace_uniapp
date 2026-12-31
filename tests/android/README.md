# Android 原生 SDK 集成检查

`NativeSdkSmoke.java` 在已安装的调试基座进程内调用插件的真实 Kotlin 入口和 HelloFace SDK。覆盖 20 项检查：未录入返回、Keystore 加密保存与解密读取、特征往返、覆盖保护、无人脸验证结果、重复请求拦截、取消确认、原任务取消、取消后继续调用、相机窗口常亮、重新采集后仍保持操作占用、重新采集后的取消与旧回调隔离、确认前不改写原基准、删除及删除后读取，以及无需本机录入的临时基准验证、真实超时结果和不落盘。

重新采集检查使用 SDK 的 `FaceCaptureConfig.builder().build()` 采集仓库虚构示例图片，通过反射将返回的 `FaceCaptureResult` 放入待确认状态，再调用相机页的重新采集方法。测试不会点击确认保存。

先安装完整自定义基座并授权相机，测试时让镜头内无人脸。测试会重启被测 App，使用随机测试 faceID，结束时删除测试基准和临时验收 App。需要 Android SDK 的 platform/build-tools、JDK 17，以及与被测基座相同的调试证书。

通过 `HELLOFACE_TEST_STOREPASS` 环境变量提供调试证书密码；若私钥密码不同，另设 `HELLOFACE_TEST_KEYPASS`。执行：

```sh
npm run android:native-check -- \
  --feature-file /本机路径/features_10000.json \
  --keystore /本机路径/demo.jks --alias 调试证书别名 \
  --device Android设备序列号
```

`--feature-file` 使用上游 HelloFace 同版本的 `platforms/Android/demo/src/main/assets/face_search/features_10000.json`，需通过 Git LFS 获取实际内容。当前验证使用上游提交 `572751458a3ea9d85ca422cecec56d115be71e4e` 的公开测试特征，脚本检查 `jdx-feature-v1` 与 HF1 格式，只取一条测试特征；测试数据与证书不入库，日志不输出特征。

默认被测包名为 `dev.helloface.uniapp.demo`，可通过 `--package` 指定其他包含本插件的调试宿主。此检查执行真实 SDK 验证调用，预期无人脸时返回 `NO_FACE_TIMEOUT`；本人识别、他人拒绝和活体防攻击仍需真人验收。

图片同步使用独立的 12 项原生检查，同时用实际 SDK 配置类核对 RGB 和 1:1 阈值边界及静默开关。此模式不启动相机。使用本仓库 AI 图片（或自行生成的虚构单人人脸）执行：

```sh
npm run android:native-check -- \
  --image-file static/demo-face.png \
  --output-feature-file /本机路径/extracted-demo-feature.json \
  --keystore /本机路径/demo.jks --alias 调试证书别名 \
  --device Android设备序列号
```

覆盖真实 `extractFeatureBlocking`、HF1 格式、无身份判定、加密保存/读取、覆盖保护、无效图/无人脸/过小人脸、失败保留基准，以及外部特征同步后往返一致。使用随机测试标识，结束清理测试基准与验收包；指定输出路径时只导出调用者提供的虚构示例特征，不在日志打印。
## 编译后的存储边界检查

`npm run android:uts-check` 及 `-- --uni-app-x` 在官方 UTS/Kotlin/DEX 与桥接 ABI 检查后，会执行 `ReferenceKeyChecks.java`。它直接加载本轮编译的 `ReferenceStore`，用 JVM JCE 提供器和 SharedPreferences/Base64 边界检查：读取缺失密钥不会生成替代密钥、已有密钥的 AES-GCM 读写，以及密文的 faceID 绑定。

该检查不连接手机，不读写真实 Keystore 或用户基准，不替代前述 Android 真机集成检查。边界代码仅用于检查，不会复制进插件或 App。

同一命令还加载实际编译的 Native 协调器，执行 `coordinator/CoordinatorChecks.java`：相机释放前保持互斥、重复取消、首个终态优先、取消确认顺序、回调重入与旧结果隔离，以及提交中不可取消。主循环、Activity 释放与日志使用可控边界，不模拟相机帧或识别通过；依赖 Gradle 缓存中的 org.json JAR。它验证协调器的时序，不替代真实 CameraX 取消/重拍回归。

同一检查还核对 uni-app Vue 的 11 个 `ByJs` options 参数必须使用生成的 JSONObject 适配器。普通 Kotlin 类型或未展开的别名即使可以编译，也不能据此认定 JS/原生转参可用；错误的 syncFaceFeature 别名产物会被此检查拒绝。uni-app x 走直接原生调用，不强加 Vue 的 ByJs 条件。
