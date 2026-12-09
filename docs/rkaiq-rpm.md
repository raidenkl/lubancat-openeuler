# rkaiq 3A 服务与它的 rpm

摄像头要出正常的图，光有驱动不够：ISP 需要知道"这张场景该曝光多久、白平衡偏哪边、
镜头对在哪"。这就是 3A（AE 自动曝光 / AWB 自动白平衡 / AF 自动对焦），
Rockchip 的实现叫 **rkaiq**（Rockchip Image Quality）。

这份文档讲三件事：为什么分成三个包、rpm 是怎么从厂商 deb 变出来的、以及它怎么被
装进 rootfs。

## 三个 SoC，三份互斥的包

| SoC | ISP 硬件版本 | 包名 | Release | `/etc/iqfiles` | 额外依赖 |
|---|---|---|---|---|---|
| rk3588 | ISP_HW_V30 | `camera-engine-rkaiq` | `1.lbc5` | 14 个 | 无 |
| rk3576 | ISP_HW_V39 | `camera-engine-rkaiq-rk3576` | `1.lbc5.rk3576` | 12 个 | `libdrm` |
| rk3566 / rk3568 | ISP_HW_V21 | `camera-engine-rkaiq-rk356x` | `1.lbc5.rk356x` | **36 个** | 无 |

必须分三个的原因：`librkaiq.so` 是**按 ISP 硬件代编的**，RK356x 的 V21 与 RK3588 的
V30 不兼容；`/etc/iqfiles/` 里的标定 json 也按传感器 + ISP 组合标定，不能混用。

三者都安装 `/usr/bin/rkaiq_3A_server` 和 `/etc/iqfiles`，所以**互斥**。互斥声明是
单项的（rpm 检查任一方即可成立）：

```spec
# camera-engine-rkaiq-rk3576 / -rk356x 里
Conflicts:      camera-engine-rkaiq
Conflicts:      camera-engine-rkaiq-rk356x   # 或 -rk3576
```

`camera-engine-rkaiq`（rk3588）本身没写 `Conflicts`，但因为另外两个都声明了指向它，
任意两个装在一起都会报冲突。

## rpm 从哪来

链路是：**厂商 deb → 解包成目录树 → `pkg/SOURCES` → spec → rpmbuild → 构建产物**。

```
                     （一次性，手工）
vendor SDK:  camera_engine_rkaiq_rk3568_arm64.deb
                    │  dpkg-deb -x / ar + tar
                    ▼
pkg/SOURCES/camera-engine-rkaiq-rk356x/
    ├── etc/iqfiles/*.json        36 个标定文件
    ├── usr/bin/rkaiq_3A_server
    ├── usr/bin/rkaiq_tool_server
    └── usr/lib/{librkaiq,libIspFec,libsmartIr,librkrawstream}.so
                    │
                    │  + pkg/SPECS/camera-engine-rkaiq-rk356x.spec
                    ▼
                    rpmbuild -bb（在构建容器里，aarch64）
                    ▼
scripts/bin/rpms/rk356x/camera-engine-rkaiq-rk356x-6.9.0-1.lbc5.aarch64.rpm
```

三个包各有自己的 `pkg/SOURCES/<name>/` 和 spec，目录大小分别是 27 MB（rk3588）、
18 MB（rk3576）、16 MB（rk356x）。这些是**入库的源文件**，不入库的是 rpm 产物。

### 1. 解包厂商 deb

厂商 SDK 里的 3A 引擎是 Debian 包。解包只是把里面的目录树摊开：

```bash
# 在 SDK 的 external/camera_engine_rkaiq 下找到 deb，例如
#   camera_engine_rkaiq_rk3568_arm64.deb
dpkg-deb -x camera_engine_rkaiq_rk3568_arm64.deb /tmp/rkaiq-rk356x
```

然后把 `usr/`、`etc/iqfiles/`、以及 deb 里的 systemd 单元（`rkaiq_3A.service`）
按原结构放进 `pkg/SOURCES/camera-engine-rkaiq-rk356x/`。

不需要的东西（调试符号、示例程序、`usr/share/doc`）在放的时候丢掉，SOURCES 里只保留
rpm 要装的那几个文件。

### 2. spec 的写法

spec 很短，关键在几处：

**`%install` 是显式文件列表**，不是 `make install`：

```spec
install -Dm755 %{_sourcedir}/camera-engine-rkaiq-rk356x/usr/bin/rkaiq_3A_server  %{buildroot}/usr/bin/rkaiq_3A_server
install -Dm755 %{_sourcedir}/camera-engine-rkaiq-rk356x/usr/lib/librkaiq.so      %{buildroot}/usr/lib64/librkaiq.so
install -m644 %{_sourcedir}/camera-engine-rkaiq-rk356x/etc/iqfiles/*.json        %{buildroot}/etc/iqfiles/
install -Dm644 %{_sourcedir}/rkaiq_3A.service                                     %{buildroot}/usr/lib/systemd/system/rkaiq_3A.service
```

注意 `usr/lib/*.so` 装到 `%{buildroot}/usr/lib64/` —— 厂商 deb 用 `usr/lib`，openEuler
aarch64 的库路径是 `usr/lib64`。

**`AutoReqProv: no`**：不让 rpmbuild 自动扫描 `.so` 的依赖。厂商二进制是交叉编译的，
自动扫描会算出一堆构建机上没有的库名，打包直接失败。需要什么依赖手工写在 `Requires:` 里
（实际只需要 `glibc >= 2.17` 和 `libstdc++`）。

**`Conflicts:`**：见上面"三个 SoC 三份包"。

**`%post` 里三重 `|| :`**：

```spec
/usr/sbin/ldconfig || :
/usr/bin/systemctl daemon-reload >/dev/null 2>&1 || :
/usr/bin/systemctl enable --now rkaiq_3A.service >/dev/null 2>&1 || :
```

因为这份包会被 `chroot` 进 rootfs 安装，chroot 里没有运行中的 systemd，
`systemctl enable` 会失败。加 `|| :` 保证安装不因此中断 —— 开机自启由镜像的
`POST_BOARD_OVERLAY` 另外建软链（见下一节）。

**`%global __os_install_post %{nil}`**：跳过 brp 系列后处理（strip、check-buildroot 等），
厂商二进制已经被 strip 过，重跑会破坏它，也浪费时间。

### 3. 构建

```bash
tools/build-rpms.sh --list                        # 看会构建哪些包、落到哪个目录
tools/build-rpms.sh                               # 全部
tools/build-rpms.sh camera-engine-rkaiq-rk356x    # 只构建一个
```

脚本按 spec 名的后缀决定输出目录（`-rk356x` → `scripts/bin/rpms/rk356x/`，
无后缀 → `rk3588`），然后 `docker exec` 进构建容器跑 `rpmbuild -bb`。为什么进容器：
宿主是 x86_64，要的是 aarch64 包，靠容器里的 qemu binfmt 完成。

`scripts/bin/rpms/` 是**构建产物，不入 git**（见 `.gitignore`）。新克隆第一次出镜像前
要先跑一次 `tools/build-rpms.sh`，否则镜像里没有 3A。

## 怎么进镜像

在 SoC conf 的 `POST_BOARD_OVERLAY()` 里，rootfs 装完包之后：

```sh
if ls "${cur_dir}/bin/rpms/rk356x/"camera-engine-rkaiq-*.rpm >/dev/null 2>&1; then
    install -d "${rootfs_dir}/opt/rpms"
    install -m644 "${cur_dir}/bin/rpms/rk356x/"camera-engine-rkaiq-*.rpm "${rootfs_dir}/opt/rpms/"
    chroot "${rootfs_dir}" /bin/sh -c 'rpm -ivh --nodeps /opt/rpms/camera-engine-rkaiq-*.rpm'
    chroot "${rootfs_dir}" /bin/sh -c 'ldconfig'
    # chroot 里 systemctl enable 不落盘，直接建 .wants 软链
    install -d "${rootfs_dir}/etc/systemd/system/multi-user.target.wants"
    ln -sf /usr/lib/systemd/system/rkaiq_3A.service \
        "${rootfs_dir}/etc/systemd/system/multi-user.target.wants/rkaiq_3A.service"
    rm -f "${rootfs_dir}/opt/rpms/"camera-engine-rkaiq-*.rpm   # 装完不留本体
fi
```

几个决定是有原因的：

- **`--nodeps`**：rpm 依赖的 `glibc` / `libstdc++` 镜像里都有，但 chroot 环境没有 rpm
  数据库的完整依赖信息，带 `--nodeps` 避免误判。
- **`chroot` 而不是往 `rootfs_dir` 里解包**：走 `rpm -ivh` 才能正确写 rpm 数据库，
  板上 `rpm -q camera-engine-rkaiq-rk356x` 能查到版本。
- **手工建 `.wants` 软链**：chroot 里没有 systemd，`%post` 的 `enable` 不生效。
- **装完删 rpm 本体**：省 1.5 MB，`/opt/rpms` 只在安装失败时留作现场补救。

## 常见问题

**没接摄像头时 `rkaiq_3A` 是 inactive**。这不是故障：`rkaiq_3A_server` 启动后遍历
`/dev/media*`，发现没有完整的 ISP + sensor 拓扑就自行退出（退出码 0）。接上摄像头、
并打开 uEnv 里的 dtoverlay 之后重启服务即可。

**iqfiles 数量随 SoC 不同**：rk356x 36 个、rk3588 14 个、rk3576 12 个。这是厂商按
各自支持的传感器出的标定集合，不是漏装。文件名里带模组型号（例如
`imx415_CMK-OT1522-FG3_CS-P1150-IRC-8M-FAU.json`），接的模组不同要选对应那份。

**板上 `systemctl status rkaiq_3A` 显示 active 但出图偏色**：先看 `/etc/iqfiles` 里的
json 与模组是否匹配，再确认驱动加载的 sensor 型号（`dmesg | grep -i imx`）。

**要换 3A 版本**：厂商出新 deb 时，替换 `pkg/SOURCES/<name>/` 下的文件和 spec 的
`Version`/`Release`，重跑 `tools/build-rpms.sh`，再重打镜像。不要把新 deb 直接拷到板上
`rpm -Uvh` —— IQ 标定要和驱动版本配套，混装容易出怪现象。
