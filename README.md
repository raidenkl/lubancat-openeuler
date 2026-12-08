# LubanCat openEuler

|          |                         |
| -------- | ----------------------- |
| **简体中文** | [English](README.en.md) |

给 LubanCat 系列单板（RK3588 / RK3588S / RK3576 / RK3568 / RK3566）构建  
openEuler 24.03 LTS SP3 镜像。基于 openEuler SBC-sig 的构建脚本，烧写走 Rockchip  
厂商的 `parameter-extboot` + `update.img` 链路。

> 上游血缘：[openEuler SBC-sig](https://atomgit.com/openeuler/SBC-sig) @ `521f1ae`（MulanPSL-2.0）。  
> 本仓库是独立的下游工程，不是 openEuler 官方发行版。

> [!WARNING]  
> **默认凭据**：镜像里 `lubancat` / `lubancat`，`sudo` 免密，桌面自动登录。  
> 这是开发/评测镜像的便利设定，**不能直接放到生产或公网**。首次登录后请改口令、  
> 删掉 `/etc/sudoers.d/` 下的 NOPASSWD、关掉 autologin。细节见  
> [docs/security-notes.md](docs/security-notes.md)。

## 镜像按 SoC 出，不按板卡

一个 SoC 一份镜像，覆盖该系列全部板卡：

| SoC        | 覆盖的板卡                                         | 状态                    |
| ---------- | --------------------------------------------- | --------------------- |
| **rk3566** | Cat-0N / 0W、Cat-1 / 1H / 1N / 1IOF / 1IOB、CM4 | ✅ 实机通过（Cat-1、Cat-0W）  |
| **rk3568** | Cat-2 / 2N / 2H / 2IO                         | ✅ 实机通过（Cat-2）         |
| **rk3576** | Cat-3 / 3-V2 / 3IO                            | ✅ 实机通过（Cat-3 V2）      |
| **rk3588** | Cat-5、Cat-4、Cat-4IO                           | ✅ 实机通过（Cat-5、Cat-4IO） |

## 快速开始

```bash
git clone git@github.com:raidenkl/lubancat-openeuler.git
cd lubancat-openeuler

# 1) 环境初始化：体检 → 拉基础镜像 → 建容器 → 拉源码（幂等，可重跑）
./scripts/init-env.sh

# 2) 出镜像（先加 --dry-run -V 可以只看将执行的命令）
tools/build-image.sh --soc rk3566 --desktop mate -y

# 3) 产物在 scripts/build/<日期>/ 下，.img.xz 用 RKDevTool / upgrade_tool 烧
```

看有哪些 SoC 可选：`tools/build-image.sh --list`。

桌面有三档，`--desktop` 指定：

| 档位         | 说明                                                        |
| ---------- | --------------------------------------------------------- |
| `ukui`（默认） | openEuler 原生观感，Qt/QML + kwin。占用大，适合 rk3576 / rk3588 和大内存板 |
| `mate`     | GTK 传统桌面，没有 QML 动画。**rk356x（尤其 1GB 的 Cat-0）建议用这个**        |
| `none`     | headless，不含桌面和 lightdm                                    |

## 编译环境准备

### 宿主要求

| 项        | 要求                                 | 说明                                         |
| -------- | ---------------------------------- | ------------------------------------------ |
| 架构       | **x86_64**                         | 目标镜像是 aarch64，靠 qemu-user binfmt 在容器里跑     |
| 系统       | Ubuntu 22.04 LTS（实测 22.04.3）       | 其他发行版只要 docker 与 binfmt 等价即可               |
| CPU / 内存 | ≥ 8 核 / ≥ 16 GiB（实测 64 核 / 62 GiB） | 内核与 rootfs 阶段在容器里跑，核多明显快                   |
| 磁盘       | **≥ 120 GiB 空闲**                   | `scripts/build/` 一次全量构建占 30–40 GiB         |
| 网络       | 首次需联网                              | 容器镜像约 200 MB，五个源码仓 5–10 GiB                |
| docker   | 20.10+（实测 27.1.1），当前用户在 `docker` 组 | rootfs / initrd / 打包都在容器里做                 |
| binfmt   | 已注册 `qemu-aarch64`                 | `ls /proc/sys/fs/binfmt_misc/qemu-aarch64` |

宿主**不需要 root 跑构建**：u-boot 在宿主原生编（不 mount 不 chroot），需要  
mount / chroot 的阶段一律回容器。

### 一键初始化

```bash
./scripts/init-env.sh                # 体检 → 拉基础镜像 → 建构建容器 → 拉源码
./scripts/init-env.sh --check        # 只体检，不改任何东西（CI/排障用）
./scripts/init-env.sh --skip-fetch   # 源码已拉过，只保证容器就绪
./scripts/init-env.sh --recreate     # 仓库换了路径，删掉旧容器重建
./scripts/init-env.sh --install-deps # 缺的 apt 包直接装（会调 sudo，显式 opt-in）
./scripts/init-env.sh --fix-perms    # 宿主编 u-boot 报「scripts/build 不可写」时修属主
```

脚本默认**不 sudo、不改 `/etc/docker/daemon.json`**，只报告缺什么并给出命令；  
`--check` 模式下没有任何写操作。

<details>

<summary>**手工分步（等价于 init-env.sh，点开）**</summary>

**1. 装宿主依赖**

```bash
# 硬依赖：拉源码、算校验用
sudo apt-get install -y git curl coreutils tar gzip

# 宿主 u-boot 源码编需要（build-image.sh 默认 --uboot-env host）
sudo apt-get install -y python2 make gcc bc bison flex device-tree-compiler cpio
```

> `python2` 是 Rockchip `u-boot/make.sh` 的硬依赖（脚本里写死 `PYTHON=python2`），  
> openEuler 24.03 容器里没有 py2，所以这一步在宿主做。  
> 装不了 python2 时用预编译 u-boot（`build_uboot_from_src=0`）或 `--uboot-env container` 绕过。

**2. docker 与 aarch64 binfmt**

```bash
sudo usermod -aG docker "$USER"        # 之后要重新登录
sudo apt-get install -y qemu-user-static binfmt-support
ls /proc/sys/fs/binfmt_misc/qemu-aarch64   # 应显示 enabled
```

binfmt 没注册时，容器里连 `uname` 都跑不起来，表现为 `exec format error`。  
另一种注册方式：

```bash
docker run --privileged --rm tonistiigi/binfmt --install arm64
```

**3. 建构建容器**

```bash
docker run -d --name oe-lubancat-build --platform linux/arm64 --privileged \
  -v "$PWD:$PWD" -w "$PWD" \
  openeuler/openeuler:24.03-lts-sp3 sleep infinity

docker exec oe-lubancat-build uname -m     # 期望 aarch64
```

两个细节：

- **仓库挂到容器里的同路径**（`-v "$PWD:$PWD"`）。`tools/build-image.sh` 从容器挂载表  
  反查"本仓库在容器里是哪个目录"，所以克隆到任意路径都能用；只有老工作区  
  （父目录挂到 `/work`、仓库在 `/work/src/SBC-sig`）走兼容回退。
- 容器是**常驻**的（`sleep infinity`），不是 `--rm`。构建分 u-boot / kernel / boot /  
  rootfs / image 五个阶段，后续阶段都要 `docker exec` 复用同一个容器。

**4. 拉源码**

```bash
./scripts/fetch-sources.sh            # 按 manifests/source-lock.yaml 的 SHA 拉 5 个仓到 src/
./scripts/fetch-sources.sh --check    # 只校验本地 SHA 是否与锁文件一致
```

锁文件固定了内核 `6.1.99`、u-boot `2017.09`、rkbin、openEuler SBC-sig 与上游内核  
五个仓的提交，构建可复现。`src/` 不进 git（见 `.gitignore`）。

</details>

### 常见失败

| 现象                                                     | 原因                   | 处理                                                      |
| ------------------------------------------------------ | -------------------- | ------------------------------------------------------- |
| `exec format error` / 容器里 `uname -m` 报错                | 宿主没注册 binfmt         | 见上方第 2 步                                                |
| `permission denied ... Docker daemon`                  | 用户不在 `docker` 组      | `sudo usermod -aG docker $USER` 后重新登录                   |
| `docker pull` 卡住                                       | Docker Hub 直连慢       | 配镜像加速，或 `docker load` 离线包                               |
| `scripts/build 不可写`（宿主编 u-boot）                        | 目录被容器内 root 写过       | `./scripts/init-env.sh --fix-perms`                     |
| 构建末尾 `No space left on device`                         | 磁盘不足                 | 清 `scripts/build/` 或换 ≥120 GiB 的盘                       |
| 「检测到 build/ 下有残留挂载」                                    | 上次构建异常退出             | `mount \| grep scripts/build` 后 `umount`，再 `losetup -d` |
| 换 SoC 后报 `afptool` / `parameter` 错、或 boot.img 里 dtb 不对 | 复用了上一个 SoC 的内核与打包中间件 | `tools/build-image.sh --purge` 后重编                      |
| `raw.atomgit.com` 返回 `429 Too Many Requests`           | 上游 raw 文件限流          | 等几分钟重跑同一条命令                                             |

## 内核 rpm（板上换内核，不用重刷镜像）

`--stage all` 走完会在 `scripts/bin/rpms/<soc>/` 额外产出两个包（排在打包之前，因为包里要带 initrd）：

| 包                                                 | 内容                                                                          | 体积     |
| ------------------------------------------------- | --------------------------------------------------------------------------- | ------ |
| `kernel-lubancat-<ver>-<rel>.aarch64.rpm`         | `Image-<kver>` / `System.map` / `config` / `initrd-<kver>` / `dtb` / `dtbo` | ~34 MB |
| `kernel-lubancat-modules-<ver>-<rel>.aarch64.rpm` | `/lib/modules/<kver>`                                                       | ~24 MB |

单独打包（需已有内核与 initrd 产物，即构建至少跑到 bootimg 阶段；宿主没有 `rpmbuild` 时脚本会自动进构建容器执行）：

```bash
tools/build-kernel-rpm.sh --soc rk3588            # 产出到 scripts/bin/rpms/rk3588/
tools/build-kernel-rpm.sh --soc rk3588 --list     # 只看会打哪些文件、多大，不打包
```

板上安装 —— **两个包放同一条命令**（`Requires` 校验版本一致；只装 image 包会报缺依赖）：

```bash
rpm -ivh xxx.rpm 
reboot && uname -r
```

回滚（`uEnv.txt` 是软链，必须改它指向的实体，否则会把软链变成普通文件、板型再也切不回来）：

```bash
T=$(readlink -f /boot/uEnv/uEnv.txt)
sed -i 's|^uname_r=.*|uname_r=<旧版本>|; s|^initrd=.*|initrd=initrd-<旧版本>|' "$T"
reboot
```

离线验收（不需要板子，在构建容器里跑）：

```bash
build/check_kernel_rpm.sh --soc rk3588
```

它会验载荷清单、依赖、`/boot` 未挂载时必须拒绝，以及把 `boot.img` 挂成 `/boot` 后  
在 `rootfs.img` 的 overlay 副本上真装一次。

必须知道的：

- `/boot` 未挂载时 `%pre` 直接拒绝安装 —— 否则 Image 会写进 rootfs 的 `/boot` 目录，  
  rpm 报成功、重启还是旧内核。
- boot 分区 256 MiB，装新版本前 `/boot` 需 ≥100 MiB 空闲，否则 `%pre` 拦截。

## 仓库结构

```
scripts/            上游构建脚本 + 本项目适配（build.sh / gen_rk_update.sh / mk_initrd.sh）
scripts/init-env.sh 编译环境初始化（体检 / 容器 / 源码）
scripts/bin/        工具、固件、厂商二进制（libmali / npu / multimedia / u-boot）
scripts/boards/     SoC 配置：rk3566/rk3568/rk3576/rk3588.conf（含 POST_BOARD_OVERLAY）+ matrix.tsv
scripts/configs/    包清单（rpmlist-*）、内核 defconfig、boot.cmd、extlinux
scripts/overlay/    rootfs 覆盖层（板型识别、音频/相机服务单元、X11 配置）
tools/              构建入口（build-image.sh 一键出镜像、build-rpms.sh 打 rkaiq 包、
                    build-kernel-rpm.sh 打内核 image/modules 双包）
pkg/                RPM 打包源（SPECS + SOURCES：camera-engine-rkaiq、kernel-lubancat*）
manifests/          构建溯源：source-lock、各版本摘要、校验和
docs/               本项目的工程文档（与上游 documents/ 区分）
build/              本地构建辅助脚本与板端测试程序（产物不入库）
src/                上游源码仓（fetch-sources.sh 生成，不进 git）
```

SoC 配置里几个关键变量：

| 变量                      | 作用                                                                                                |
| ----------------------- | ------------------------------------------------------------------------------------------------- |
| `dtb_name`              | 初始 dtb（通用镜像是 `*-generic`）                                                                         |
| `soc_name`              | **SoC 家族名**，下游按它找 `uEnv/rk356x/` 这类目录，所以 rk3566/rk3568 都写 `rk356x`                                |
| `loader_prefix`         | 决定 `RK3566MINIALL.ini` / `RK3568MINIALL.ini`，缺省按 `soc_name` 推导，但 `rk356x` 会被推成 3566，所以 3568 必须显式写 |
| `extboot_generic_first` | 1 = 首启用 generic dtb 再按 SARADC 切                                                                   |
| `local_uboot_dir`       | 预编译 u-boot 目录；源码编时是回拷目标                                                                           |

## 与上游的关系

- 仓库第 1 个 commit 是 **openEuler SBC-sig @521f1ae 的原始树**，未含本项目任何改动，  
  因此 `git diff` 可零噪声对照上游。
- 我们的适配从第 2 个 commit 起，逐条记录在 [docs/upstream-sync.md](docs/upstream-sync.md)。
- 本工程**不向上游提 PR**，仅作为独立下游维护。


## 已知限制

- **rk356x 的 1GB 板（Cat-0）不要用 UKUI**：UKUI 空载就要 600–900 MB，会在 1GB 上  
  触发 OOM；MATE 空载 350 MB 左右，是这块板的实际选择。
- 本工程自行生成 `parameter.txt`（boot 分区 256 MiB），**严禁与原厂 parameter 交叉烧写**。
- **桌面走 mesa/llvmpipe 软件渲染**：X11 没有 Mali 的 DRI2/GLX 集成，属预期。  
  GPU 本身可用（`Mali-G52` / OpenGL ES 3.2），但要经 GBM 平台使用，例如  
  `mali-env <程序>`；桌面级 GPU 加速要另做 Wayland 或给 X 提供 Mali GLX，不在当前范围。
- 摄像头默认不启用：`/boot/uEnv/uEnv.txt` 里的 dtoverlay 是注释态，要手工打开。
- 只在 x86_64 宿主 + docker 下验证过；原生 aarch64 宿主理论上可用，未验证。

## License

本项目整体遵循 MulanPSL-2.0（见 [LICENSE](LICENSE)）。  
`scripts/`、`documents/` 等源自 openEuler SBC-sig @521f1ae，同为 MulanPSL-2.0；  
对其的修改见 [NOTICE](NOTICE) 与 git 历史。仓库内捆绑的第三方二进制遵循各自原始许可，  
见 [docs/third-party.md](docs/third-party.md)。
