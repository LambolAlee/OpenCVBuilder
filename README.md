# OpenCVBuilder

OpenCV Custom Builder

### 介绍

OpenCV在OCR中只是做图像的读取保存、编解码、缩放等，可以去除大部分功能模块，保留几个核心功能模块即可。

[模块定制说明](https://docs.opencv.org/4.9.0/db/d05/tutorial_config_reference.html)

最后利用Github Actions进行编译。

### 关于Windows静态链接CRT

编译选项添加BUILD_WITH_STATIC_CRT=ON

## 编译环境

### Android

| 操作系统         | ndk          |
|--------------|--------------|
| ubuntu 22.04 | 25.2.9519653 |

### HarmonyOS(ohos)

| 操作系统         | sdk   | ndk       |
|--------------|-------|-----------|
| ubuntu 22.04 | 4.1.4 | 4.1.10.5  |
| ubuntu 22.04 | 5.1.0 | 5.1.0.107 |

### Windows

| 操作系统 | vs版本   | JDK | ant     |
|------|--------|-----|---------|
| 2019 | vs2015 | 8   | 1.10.14 |
| 2019 | vs2017 | 8   | 1.10.14 |
| 2019 | vs2019 | 8   | 1.10.14 |
| 2022 | vs2022 | 8   | 1.10.14 |

- vs2019和vs2022支持arm64平台

### Ubuntu

| 操作系统         | gcc    | libc | binutils | JDK | ant     |
|--------------|--------|------|----------|-----|---------|
| ubuntu 14.04 | 4.8.4  | 2.19 | 2.24     | 8   | 1.10.14 |
| ubuntu 16.04 | 5.4.0  | 2.23 | 2.26.1   | 8   | 1.10.14 |
| ubuntu 18.04 | 7.5.0  | 2.27 | 2.30     | 8   | 1.10.14 |
| ubuntu 20.04 | 9.4.0  | 2.31 | 2.34     | 8   | 1.10.14 |
| ubuntu 22.04 | 11.4.0 | 2.35 | 2.38     | 8   | 1.10.14 |

- 因ubuntu14.04 arm64 gcc4.8.4 libwebp会导致编译错误，故BUILD_WEBP=OFF
- 因ubuntu14.04 386 gcc4.8.4 libopenexr会导致编译错误，故BUILD_OPENEXR=OFF

### zig toolchain

| 操作系统         | zig    |
|--------------|--------|
| ubuntu 22.04 | 0.13.0 |

### musl gcc toolchain

| 操作系统         | musl   |
|--------------|--------|
| ubuntu 22.04 | 13.2.0 |

### Macos

| 操作系统   | JDK | ant     |
|--------|-----|---------|
| 10(失效) | 8   | 1.10.14 |
| 11(失效) | 8   | 1.10.14 |
| 12(失效) | 8   | 1.10.14 |
| 13     | 8   | 1.10.14 |
| 14     | 11  | 1.10.14 |

- github action 已不支持低版本macos runner

### 如果7z包解压出错

- 需要安装最新版的7zip工具，https://www.7-zip.org/download.html

### 关于Visual Studio 2022 MSVC编译器安装

- 删除旧版:```C:\Program Files (x86)\Microsoft Visual Studio\Installer\InstallCleanup.exe```
- https://learn.microsoft.com/en-us/visualstudio/releases/2022/release-history
- 下载LTSC 17.12或选择以下链接
- https://aka.ms/vs/17/release.LTSC.17.12/vs_buildtools.exe
- https://aka.ms/vs/17/release.LTSC.17.12/vs_professional.exe
- https://aka.ms/vs/17/release.LTSC.17.12/vs_enterprise.exe
- 勾选: "使用 C++ 的桌面开发"
- 在"SDK、库和框架"中勾选：

```
适用于最新v143生成工具的C++ATL(ARM)
适用于最新v143生成工具的C++ATL(ARM64/ARM64EC)
适用于最新v143生成工具的C++ATL(x86和x64)
```

- 在"编译器、生成工具和运行时"中勾选：

```
MSVC v143 - VS 2022 C++ ARM 生成工具(最新)
MSVC v143 - VS 2022 C++ ARM64/ARM64EC 生成工具(最新)
MSVC v143 - VS 2022 C++ x64/x86 生成工具(最新)
```

## Python 精简构建（Windows 32 位）

> 本章节是本 fork 新增的内容，不影响上面原有的 C++ SDK 构建流程，两者互不干扰。

### release 里的 7z 是什么

release 中下载的 7z 是**C++ SDK**，不是 Python 包，所以解压后无法 `import cv2`：

| 路径 | 用途 |
| --- | --- |
| `include/` | OpenCV C++ 头文件 |
| `libs/` | 静态库（`opencv_core4110.lib`、`opencv_imgproc4110.lib` 等，文件名末尾是版本号 4110） |
| `bin/opencv4/*.cmake`、`bin/OpenCVConfig.cmake` | CMake 配置文件，供 `find_package(OpenCV)` 使用 |
| `versions.txt`、`LICENSE` | 版本号与许可证 |

`opencv-<版本>-windows-<工具集>-<架构>-<CRT>[-java]-<日期>.7z` 的命名含义：

- `vs2015` / `vs2019` / `vs2022`：编译用的 MSVC 工具集（`v140` / `v142` / `v143`）
- `x86` / `x64` / `arm64`：目标架构，`x86` 就是 32 位（cmake 里叫 Win32）
- `md` / `mt`：`md` 动态链接 CRT（依赖 VC++ 运行库），`mt` 静态链接 CRT（依赖更少，体积更大）
- `java`：额外附带了 OpenCV Java 绑定

`opencv4_cmake_options.txt` 里 `BUILD_opencv_python3=OFF`，所以**原始的 C++ 构建不产出 Python 绑定**。这就是本 fork 新增下面这套 Python 构建的原因。

### 为什么需要单独的 Python 构建

Python 官方包 `opencv-python`（非 headless）在 32 位 Windows 上约 80MB，其中很大一部分是 videoio、dnn、GUI 等模块；`rapidocr` + 简单的图像预处理（读图、缩放、二值化、轮廓、透视变换、写图）只用到 `core`、`imgproc`、`imgcodecs` 三个模块。

这套构建只编译这三个模块 + Python 绑定，其余全部关闭，产物体积大幅下降；同时用静态 CRT（`/MT`）编译，目标机器不需要安装 VC++ 运行库，兼容 Windows 7。

实测（OpenCV 4.11.0 / CPython 3.8.10 win32，VS2019 工具集 v142，静态 CRT）：`cv2.pyd` 从官方的 48.3MB 降到 **7.7MB**，wheel 从官方的 29MB 降到 **2.8MB**；PE 导入表只剩 `KERNEL32.dll` 和 `python38.dll`（没有 `USER32`/`GDI32`/`ole32`/Media Foundation/d3d11，也没有任何 VC++ 运行库）。

### 构建产物

| 产物 | 说明 |
| --- | --- |
| `opencv_python_headless-4.11.0.86-cp38-cp38-win32.whl` | pip 可安装的 wheel |
| `cv2-4.11.0.86-cp38-win32-trimmed.zip` | 解压出的 `cv2` 文件夹可直接放进 `site-packages` |
| `SHA256SUMS.txt` | 校验值 |

wheel 的版本号沿用 `opencv-python` 的命名规则（`4.11.0.86`），但它**不是 PyPI 上的同名包**，只是把版本号对齐，方便 `rapidocr` 一类依赖 `opencv-python-headless>=4.5.1.48` 约束的库能满足条件。

### 如何触发构建

在 fork 的仓库页面进入 **Actions → windows-python → Run workflow**，可选项：

| 输入 | 默认 | 说明 |
| --- | --- | --- |
| `opencv_version` | `4.11.0` | OpenCV 的 git tag |
| `vs_ver` | `v142` | `v142`（VS2019，兼容 Windows 7）或 `v143`（VS2022） |
| `crt` | `mt` | `mt` 静态 CRT（推荐）/ `md` 动态 CRT |
| `publish_release` | 关闭 | 勾选后额外把这些产物上传到 GitHub release |

构建完成后在本次运行的 **Artifacts** 里下载 `python-wheel-win32`。整个构建约 20~40 分钟，其中编译 OpenCV 占大部分时间。

### 两种使用方式

1. **pip 安装 wheel**

   ```bash
   pip install opencv_python_headless-4.11.0.86-cp38-cp38-win32.whl
   ```

2. **直接替换现有 cv2 目录**（适合已经打包分发的便携环境）

   解压 `cv2-4.11.0.86-cp38-win32-trimmed.zip`，把里面的 `cv2` 文件夹覆盖到目标环境的 `site-packages\cv2`，然后把旧的 `opencv_python-*.dist-info` 删掉即可。注意只能覆盖 `cv2` 目录本身，不要动 `numpy` 等其它包。

### 这个构建里有什么 / 没有什么

保留：

| 模块 | 能力 |
| --- | --- |
| `core` | `Mat`、`UMat`、算术与位运算、`split`/`merge`、`mean`、`reduce`、`rotate`、`invert`、`multiply`、`norm` 等 |
| `imgproc` | `cvtColor`、`resize`、`copyMakeBorder`、`warpPerspective`、`getPerspectiveTransform`、`threshold`、`equalizeHist`、`dilate`/`erode`、`findContours`、`boundingRect`、`minAreaRect`、`boxPoints`、`fillPoly`/`polylines`、`putText`、`GaussianBlur`、`Canny` 等 |
| `imgcodecs` | `imread`/`imwrite`/`imencode`/`imdecode`，支持 BMP、PNG、JPEG |

关闭（这些接口在新包里不存在，调用会报 `AttributeError`）：`highgui`（`imshow`/`namedWindow`/`waitKey`）、`videoio`（`VideoCapture`/`VideoWriter`）、`dnn`、`features2d`、`photo`、`calib3d`、`video`、`objdetect`、`stitching`、`ml`、`flann`、`gapi`。图片格式里 TIFF、WebP、OpenEXR 等也一并关闭。

对于 OCR 类任务（`rapidocr` + 图像预处理 + 结果写盘）这套组合已经足够：`rapidocr` 的核心链路就是 `imread`/`cvtColor`/`resize`/`warpPerspective`/`imwrite`。

### 验收清单

构建流程里的自动验收（L1）：

- cmake 配置成功，`BUILD_opencv_python3=ON`，且构建后生成 `cv2*.pyd` 与 `cv2/__init__.py`（loader 在 `python_packages/cv2` 或 `python_loader/cv2` 下）
- wheel 结构校验：包含 `cv2/cv2.pyd`、`cv2/__init__.py`、`cv2/config-3.py`、`dist-info/METADATA`、`dist-info/RECORD`
- 冒烟测试：用产物解释器导入 `cv2`，跑一遍合成表格的轮廓检测与透视变换链路，检查 PNG/BMP 编解码无损，并解析 PE 导入表确认只依赖 `KERNEL32.dll` + `python38.dll`（静态 CRT 生效、`MF*/dxgi/d3d11` 已随 videoio 裁掉）。同时校验 `cv2.Mat`、`cv2.misc`、`cv2.typing` 等纯 Python 子包与官方 wheel 一致

本地对真实业务代码做覆盖度自检（L2），无需运行业务：

```bash
python scripts/check-cv2-api-coverage.py --cv2-root <site-packages 目录> --source <业务代码目录或文件>
```

脚本用 `ast` 静态扫描 `cv2.xxx` 引用，再导入新的 `cv2` 逐个检查是否存在，缺失会打印文件:行号和最接近的可用接口名。它可以证明"业务代码调到的每个接口都还在"，但**不能证明识别质量**。

真实表格的识别效果（L3）需要手工验证：用新 `cv2` 替换后跑一次真实医院表单的识别，确认不报 `AttributeError`、不报 `cv2.error: image is empty`，且识别结果与替换前一致。

如果替换后出现 `DLL load failed while importing cv2`，说明 CRT 或依赖 DLL 不匹配；出现 `AttributeError: module 'cv2' has no attribute 'xxx'`，说明该接口在裁剪范围内，需要把它补回 `opencv4_cmake_options_py.txt` 重新构建。

配置日志里出现 `CMake Warning ... OpenCV: unrecognized target processor configuration` 和 `SIMD extensions not available for this CPU (Win32)` 属正常现象：32 位构建下 OpenCV 识别不到 x86_64 目标，会跳过 SSE/AVX 优化，走通用实现。功能完全不受影响，只是 `resize`、`warp*` 这类逐像素操作略慢（OCR 的主要耗时在 onnxruntime 推理，不在这些函数上）。若确实需要启用，可在 `opencv4_cmake_options_py.txt` 里自行追加 `-DCPU_BASELINE=SSE2` 后重新构建并做一次真实业务回归。

## 其它说明

- 4.9.0 Windows WITH_OPENCL=ON, for opencv-rust
- 4.10.0开始提高了对gcc版本的要求，故缺少某些平台的包
- 4.11.0取消ppc64le版本