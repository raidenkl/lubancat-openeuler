# 镜像编译流程

这篇讲清楚一件事：从 `tools/build-image.sh` 一条命令，到一个能烧的 `update.img`，
u-boot、内核、rootfs 各自的配置是怎么选出来的，产物怎么拼在一起的。

读完你应该能回答：

- 为什么同一份 `rk3568_defconfig` 能同时产出 RK3566 和 RK3568 的 u-boot
- 内核的 defconfig、dtb、dtbo 分别从哪里来
- rootfs 里的包是谁决定的，overlay 又是什么
- 内核编出来的 484 个 `.ko` 是怎么进到 rootfs 镜像里的
- 为什么要单独拿一步把 UUID 换一遍

## 一张图

```
tools/build-image.sh --soc rk3566 --desktop mate
│
├─ 读 scripts/boards/matrix.tsv        → 内核 defconfig、内核分支、状态
├─ 读 scripts/boards/rk3566.conf       → dtb、soc_name、u-boot 配置、boot 大小、板级 overlay
├─ 选桌面 mate                          → scripts/configs/common/rpmlist-mate
├─ 检查 .done（换 SoC 或换桌面就清掉中间产物）
│
└─ scripts/build.sh  -c <defconfig> -b <branch> -s <rpmlist> --layout vendor
   │
   ├─ [1] uboot   → scripts/build_u-boot.sh        宿主执行，源码编或拷预编译
   ├─ [2] kernel  → scripts/build_boot.sh --stage kernel    ⇒ Image + dtb + dtbo + kernel-modules
   ├─ [3] rootfs  → scripts/build_rootfs.sh         dnf 装包 + overlay ⇒ rootfs.img
   ├─ [4] bootimg → scripts/build_boot.sh --stage bootimg   chroot 生成 initrd ⇒ boot.img
   └─ [5] image   → scripts/gen_rk_update.sh        模块入 rootfs、换 UUID、打包 ⇒ update.img
```

阶段之间靠 `scripts/build/.done` 记进度，单独重跑某一阶段时，前面的阶段不会重做。
换 SoC 时 `build-image.sh` 会主动清 `.done` 和 `rkpack/`，因为内核产物和打包中间件
都是按 SoC 落盘的，不清会串味（表现为 `afptool` 报错或 boot.img 里出现上一个 SoC 的 dtb）。

## 入口：build-image.sh 做了什么

它只做编排，不编译任何东西：

1. **解析 SoC**。`--soc rk3566|rk3568|rk3576|rk3588`，四个值各自独立。早先是
   `rk3566/rk3568` 合并成 `rk356x`、靠板卡 conf 区分的，后来发现两者真正的硬差异只有
   loader 的 DDR 参数，dtb 和内核配置完全一样，就改成了按 SoC 组织。
2. **查矩阵**。`matrix_row` 从 `matrix.tsv` 取该 SoC 的内核 defconfig 和分支。
3. **读 SoC 配置**。`conf_get` 在子 shell 里 `source boards/<soc>.conf`，取 `dtb_name`、
   `soc_name`、`uboot_defconfig`、`uboot_fragment`、`local_uboot_dir`、`boot_size` 等。
4. **选桌面**。`ukui` → `rpmlist-lubancat-desktop`，`mate` → `rpmlist-mate`，
   `none` → `rpmlist-headless`。这个 rpmlist 会一路传到 rootfs 阶段。
5. **清场**。SoC 或桌面变了就清中间产物（内核、rkpack、`.done`），但保留
   `openeuler_gcc_arm64le` 交叉工具链（重下很慢）。
6. **调 build.sh**。把上面的参数转成 `-c/-b/-s/--layout` 传下去，`--uboot-env` 决定
   u-boot 在宿主编还是容器编。

镜像名也在这里定：`openEuler-24.03-LTS-SP3-RK3566-aarch64-mate-<commit>-<日期>`。

## [1] u-boot：一份 defconfig，两种 SoC

**配置从哪来**：`boards/<soc>.conf` 里的三个变量。

| 变量 | rk3566 | rk3568 | rk3576 | rk3588 |
|---|---|---|---|---|
| `uboot_defconfig` | `rk3568_defconfig` | `rk3568_defconfig` | `rk3576_defconfig` | `rk3588_defconfig` |
| `uboot_fragment` | `rk3566.config` | — | — | — |
| `build_uboot_from_src` | 1 | 1 | 1 | 1 |
| `local_uboot_dir` | `bin/u-boot/rk3566` | `bin/u-boot/rk3568` | `bin/u-boot/rk3576` | `bin/u-boot/rk3588` |

**两条路径**：

- **源码编**（目前四个 SoC 都是）：`build_u-boot.sh` 在宿主跑（Rockchip 的 `make.sh`
  写死 `PYTHON=python2`，容器里没有 py2）。流程是
  `make <defconfig>` → `make <fragment>`（`rk3566.config` 这种小片段，改
  `CONFIG_LOADER_INI`）→ `./make.sh <soc>` 出 `uboot.img` 和 `MiniLoaderAll.bin`。
- **预编译**（回退路径）：去掉 conf 里的 `build_uboot_from_src`，直接拷
  `local_uboot_dir` 下的 `u-boot.itb` 和 `MiniLoaderAll.bin`。`bin/u-boot/<soc>/`
  仍保留入库的厂商产物，作为这条回退路径的来源。

**rk3588 有个额外约束**：源码编产出的是 FIT(atf+optee+uboot) 并**对齐到 8 MiB** 的
`uboot.img`，而厂商预编译的 `u-boot.itb` 只有 3.92 MB。所以 `rk3588.conf` 需要
`rk_uboot_sectors=0x4000`（8 MiB），否则打包时报
`uboot.img 8388608 > partition 4194304`。代价是 boot 分区起始 offset 从 `0x6000`
后移到 `0x8000`，parameter 布局与旧镜像不同（整盘烧写无碍，别混用 parameter）。

**为什么 3566 和 3568 共用 `rk3568_defconfig`**：u-boot 的 defconfig 决定的是
"板级支持包"，DDR 频率这类参数在 loader 里，不在 u-boot 里。真正的分叉点是
`uboot_fragment` 和 `loader_prefix`。

**loader 怎么选**：`gen_rk_update.sh` 里

```sh
loader_prefix=${loader_prefix:-${soc_name}}
[ "${loader_prefix}" = rk356x ] && loader_prefix=rk3566
rk_loader_ini=${rk_loader_ini:-${loader_prefix^^}MINIALL.ini}
```

`RK3566MINIALL.ini` 和 `RK3568MINIALL.ini` 都在 `rkbin/RKBOOT/` 下，区别是 DDR 初始化
参数（1056 MHz vs 1560 MHz）。注意这里的兜底：**`rk356x` 会被推成 rk3566**，所以
rk3568 的 conf 必须显式写 `loader_prefix=rk3568`，否则 RK3568 板子拿到的是 RK3566 的
DDR 参数，上电直接没输出。

## [2] kernel：defconfig 一次编译，产物分三份

**配置从哪来**：`matrix.tsv` 第三列的 `kern_defconfig`，四个 SoC 分别是：

```
rk3566 / rk3568 → lubancat_linux_rk356x_defconfig
rk3576          → lubancat_linux_rk3576_defconfig
rk3588          → lubancat_linux_rk3588_defconfig
```

这三个文件在 `scripts/configs/common/` 下，是**完整覆盖版**，不是增量片段。以 rk356x
那份为例，跟厂商 defconfig 的差异主要在 `CONFIG_LOCALVERSION="-rk356x"`（版本号带后缀，
`uname -r` 变成 `6.1.99-rk356x`）和关掉 `CONFIG_WERROR`（交叉编译时警告太多）。

**编什么**（`build_boot.sh` 的 `make_kernel_if_needed` + `install_kernel`）：

1. `make <defconfig>` → `make Image` → `arch/arm64/boot/Image`
2. **同族的全部 dtb** 都会编（`rk356x-lubancat-*.dtb`），不是只编一块板的
3. **overlay 下的全部 dtbo** 也会编（`dtb/overlay/*.dtbo`），这些是摄像头、屏幕的
   设备树片段
4. `make modules_install INSTALL_MOD_PATH=<workdir>/kernel/kernel-modules`

产物落两处：

```
scripts/build/kernel/
├── boot/                       ← install_kernel 拼的启动目录
│   ├── Image
│   ├── dtb/                    ← 全族 dtb
│   └── dtb/overlay/            ← 全族 dtbo
└── kernel-modules/
    └── lib/modules/6.1.99-rk356x/   ← 484 个 .ko（rk356x）
```

**初始 dtb 是 generic**。`rk-kernel.dtb` 软链指到 `dtb/<dtb_name>.dtb`，而
`extboot_generic_first=1` 时 `dtb_name` 是 `rk356x-lubancat-generic`。这样镜像在任何
同族板子上都能先起来，首启由 `board-init` 读 SARADC 换成实板 dtb。这就是"一份镜像
通吃同族"的实现方式 —— 不靠构建期区分，靠首次启动时识别。

## [3] rootfs：包清单 + 覆盖层

这是最"费时间"的一步（25–45 分钟），做的事其实很直白：

```
1. dnf --installroot=<rootfs_dir> 逐个装 rpmlist 里的包
2. 铺 overlay（scripts/overlay/common + 项目自己的 overlay 目录）
3. 执行 conf 里的 POST_BOARD_OVERLAY（驱动、桌面栈、rkaiq 安装等）
4. rootfs 目录 → rootfs.img（ext4）
```

**包清单**：`rpmlist-mate` 70 行，分两类。前 30 行左右是基础包
（`dnf`/`vim`/`NetworkManager`/`openssh`/`parted`/`linux-firmware` 等），后面是
WiFi 工具链（`NetworkManager-wifi`/`wireless-regdb`/`iw`）、摄像头工具（`v4l-utils`）、
X 栈（`xorg-x11-server` 等）和 MATE 组件（`mate-session-manager`/`marco`/`caja`/
`mate-panel` 等）。

两个关于 rpmlist 的硬规矩：

- **不能有注释行**。`build_rootfs.sh` 是把每行当包名直接 `dnf install` 的，写
  `# 说明` 会被当成包名，报 `No match for argument: #`。
- **装包是逐个进行的**，日志里每个包一行 `INFO, xxx installed.`，方便定位卡在哪个包。

**overlay** 是直接 `cp -a` 进 rootfs 的目录树，分两层：

- `scripts/overlay/common/` —— 全系共用（板型识别 `board-init.sh`、音频初始化
  `audio-init.sh`、X11 配置、systemd 单元）
- `scripts/overlay/lubancat-5/` —— 板级共用那套（首次启动扩容、`firstboot.sh`）

**POST_BOARD_OVERLAY** 是 SoC conf 里的一个函数，在 rootfs 装好包之后执行，处理
"跟 SoC 绑定的东西"：

| 段落 | 做了什么 |
|---|---|
| 驱动 | 解包 `bin/libmali/mali-g52-g13p0.tar.gz` 到 `/usr/lib64/mali`，写 `mali-env` 脚本（不写全局 `LD_LIBRARY_PATH`，Mali 的 `libgbm` 会破坏 Xorg 的 glamor） |
| 桌面栈 | lightdm enable、自动登录（`autologin-session=${lbc_desktop}`）、光标主题（kcminputrc 或 xsettingsd）、`20-swcursor.conf`、`10-rockchip-primary.conf`（主 GPU 必须是显示子系统，否则 X 会选中 NPU 注册的 card1 并 Fatal） |
| 多媒体 | `librga`、`librockchip_mpp`、gst 插件、`99-rockchip-permissions.rules` |
| NPU | `librknnrt.so` → `/usr/lib64` |
| 摄像头 | `chroot rpm -ivh --nodeps` 装预构建的 rkaiq 包，装完删 rpm 本体、手工建 `.wants` 软链（chroot 里 `systemctl enable` 不落盘） |

## [4] bootimg：chroot 生成 initrd，再拼 boot 分区

`build_boot.sh --stage bootimg` 做两件事：

1. **生成 initrd**：`chroot` 进 rootfs 跑 `mk_initrd.sh`，用的是 rootfs 里的
   dracut/脚本，所以必须等 rootfs 就绪。产物 `initrd-6.1.99-rk356x`。
2. **拼 boot.img**：`dd` 一个 `boot_size`（256 MiB）的空文件 → `mkfs.ext2` →
   mount → 拷 `Image`、`dtb/`、`dtb/overlay/`、`uEnv/`、`initrd-*` → 改 `uEnv.txt`
   里的 `uname_r`/`initrd`/`size`。

boot 分区是 **ext2 + 固定 256 MiB**，全系统一，参数在 conf 的 `boot_size`。

## [5] image：模块入 rootfs、换 UUID、打包

`gen_rk_update.sh` 是最后一步，也是容易出问题的一步。它按顺序做：

**① 拷三个大件到 `rkpack/Image/`**：`MiniLoaderAll.bin`、`uboot.img`、`boot.img`。

**② 内核模块进 rootfs**（对应注释 `4.1` 段）。这一步不在 `build_rootfs.sh` 里，而在
打包脚本里，原因是 `rootfs.img` 是 `build_rootfs.sh` 直接产出的 ext4 镜像，而
`modules_install` 的产物在 `workdir/kernel/kernel-modules`。`gen_rk_update.sh` 把
`rootfs.img` mount 起来，把模块整目录拷进去：

```sh
mount -t ext4 rkpack/Image/rootfs.img ${rootmnt}
rm -rf ${rootmnt}/lib/modules
cp -rfp kernel/kernel-modules/lib/modules ${rootmnt}/lib
depmod -b ${rootmnt} ${kver}         # 在宿主对挂载点生成 modules.dep
ko_n=$(find ${rootmnt}/lib/modules/${kver} -name '*.ko' | wc -l)
LOG "install kernel modules ${kver} into rootfs: ${ko_n} ko"
```

三个细节值得记：

- `/lib` 是 `usr/lib` 的软链（usrmerge），写 `${rootmnt}/lib` 实际落到 `usr/lib`
- `depmod -b` 在宿主跑，因为 rootfs 里的 `depmod` 是 aarch64 的，宿主 x86_64 跑不了
- 不做这步的话，镜像能启动，但 `/lib/modules` 是空的 —— `rtl8821cu`、`btusb`、
  `option`（4G 模块）这些模块化驱动全部缺失，表现是 WiFi 没有、蓝牙起不来

**③ 换 UUID**。`build_rootfs.sh` 每次重建 `rootfs.img`，ext4 UUID 都不一样；而
`boot.img` 里的 `uEnv.txt` 和 `extlinux.conf` 里写的是构建期占位值
（`614e0000-0000-4b53-8000-1d28000054a9`）。如果不换，内核启动时按 UUID 找不到根分区。

```sh
tune2fs -U ${rootfs_uuid} rkpack/Image/rootfs.img        # rootfs 固定成 6f1c2a10-...
sed -i "s|614e0000-...|${rootfs_uuid}|g" bootmnt/uEnv/*.txt   # boot 分区内的占位值换掉
```

boot 分区的 ext2 UUID 也固定（`b0070000-...`），`/etc/fstab` 里 `/boot` 用这个 UUID
挂载 —— 这是为了解决 SD 卡和 eMMC 都刷过镜像时，`LABEL=boot` 会挂到另一块盘的问题。

**④ 打包**：`parameter.txt`（分区表）+ `package-file` → `afptool` 打 `update.img` →
`rkImageMaker` 把 loader 包进去 → 校验（解开再验 UUID）→ `xz` 压缩。

产物：

```
scripts/build/<日期>/
├── openEuler-...-RK3566-aarch64-mate-<commit>-<日期>.img.xz
└── openEuler-...-RK3566-aarch64-mate-<commit>-<日期>.img.xz.sha256sum
```

## 几个容易踩的坑

**换 SoC 必须清场**。`kernel/` 里是某个 defconfig 的产物，`rkpack/` 里是上一个 SoC 的
boot.img 和 parameter。不清会复用，表现为 `afptool` 报错或 boot.img 里 dtb 不对。
`build-image.sh` 会自动清，手工分段跑时要注意。

**`soc_name` 不是 SoC 型号**。rk3566 和 rk3568 的 conf 里 `soc_name` 都写 `rk356x`，
因为下游是按家族名找 `uEnv/rk356x/` 目录的。写错不会报错，`build_boot.sh` 那句
`cp ... || true` 会静默漏拷 uEnv，结果是首启黑屏。

**`bin/u-boot/<soc>/` 是回退路径的来源，不是主路径**。四个 SoC 现在都走源码编
（`build_uboot_from_src=1`），`local_uboot_dir` 实际只作为回拷目标；`uboot_install_to_bin=1`
时才会把编出来的产物写回该目录（默认 0，不回拷）。目录里的厂商产物保留着，去掉
`build_uboot_from_src` 就能退回预编译。

**`--repo-file` 是相对项目根的路径**。它会被传进容器，传宿主绝对路径容器里找不到。
默认值是 `raw.atomgit.com` 上的 `generic.repo`，遇到 429 限流就等几分钟重跑。

## 想只看某一阶段

```bash
# 只看参数，不执行
tools/build-image.sh --soc rk3566 --desktop mate --dry-run -V

# 只重打镜像（复用已有 rootfs 和 boot.img）
tools/build-image.sh --soc rk3566 --desktop mate --stage image -y

# 只编内核
tools/build-image.sh --soc rk3566 --stage kernel -y
```

阶段可选：`all | uboot | kernel | boot | rootfs | image`。单独跑 `bootimg` 要求内核和
rootfs 都已就绪（initrd 要 chroot 进 rootfs 生成）。
