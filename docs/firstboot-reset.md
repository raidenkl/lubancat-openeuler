# 重新执行首次初始化

镜像里有几个"只跑一次"的初始化动作，跑完会留下标记文件，之后再也不执行。
需要重来（换板、重做主机名、排查首启问题）时，删掉对应标记再重启即可。

## 三个启动服务的实际性质

| 服务 | 作用 | 触发条件 | 能否重跑 |
|---|---|---|---|
| `lubancat-board-init` | 读 SARADC 认出实板 → 切 `rk-kernel.dtb` / `uEnv.txt` → 重启一次生效 | **`/boot/boot_init` 不存在** | ✅ 删标记即可 |
| `lubancat-firstboot` | 生成 machine-id、唯一主机名、SSH 主机密钥 | **`/var/lib/lubancat/firstboot.done` 不存在** | ✅ 删标记即可 |
| `lubancat-growfs` | 把 rootfs 扩到分区实际大小 | **无标记**，每次启动比对块数，相等就退出 | ❌ 无需也无法重跑 |

`lubancat-growfs` 是幂等的（不写 marker，每次启动比对 FS 块数与分区块数，
一致时约 10 ms 退出）。它已经是满的就是满的，重跑没有意义。

另外 `lubancat-audio-mixer`（音频通路初始化）**每次启动都会跑**，不涉及重跑问题。

## 在运行的系统上重跑

**① 重新判板**（会切 dtb/uEnv 并自动重启一次）

```sh
rm /boot/boot_init
reboot
```

**② 重新生成主机名 / machine-id / SSH 密钥**

```sh
rm /var/lib/lubancat/firstboot.done
systemctl restart lubancat-firstboot     # 或直接 reboot
```

**两个都重来**：

```sh
rm -f /boot/boot_init /var/lib/lubancat/firstboot.done
reboot
```

注意分区归属：`/boot` 挂在 `boot.img`（p2 分区）上，所以 `/boot/boot_init`
实际写在那个 ext2 分区里；`/var/lib/lubancat/` 在 rootfs（p3）上。

## 系统起不来时，用读卡器改卡

卡的分区布局：

| 分区 | 内容 | 文件系统 |
|---|---|---|
| p1 | uboot | — |
| p2 | boot（256 MiB） | ext2 |
| p3 | rootfs | ext4 |

```bash
# Linux 下（卡识别为 /dev/sdX）
sudo mkdir -p /mnt/boot /mnt/root

sudo mount /dev/sdX2 /mnt/boot
sudo rm -f /mnt/boot/boot_init
sudo umount /mnt/boot

sudo mount /dev/sdX3 /mnt/root
sudo rm -f /mnt/root/var/lib/lubancat/firstboot.done
sudo umount /mnt/root
```

之后正常插卡启动，两个服务会自动补跑。

**Windows 下无法直接改 ext2/ext4**，需要 Ext2Fsd、Paragon 这类工具，或在 WSL 里
挂载；最省事的做法还是插回板子在 Linux 里操作。

## 修改烧录前的 .img 文件

镜像本身是 Rockchip 的 `update.img`，里面包着 `parameter.txt` + `boot.img` +
`rootfs.img`，**不能直接挂载成文件系统**。要改标记只能解包再重打包：

```bash
# 在构建机上
cd scripts/build/rkpack
./afptool -unpack Image/update.img out/
# 改 out/boot.img（ext2）里的 boot_init
# 或 out/rootfs.img（ext4）里的 /var/lib/lubancat/firstboot.done
./afptool -pack out/ new_update.img
./rkImageMaker -RK3566 MiniLoaderAll.bin new_update.img new_update.img   # 重新加壳
```

但这属于重新制作镜像，一般不需要 —— 烧录后的第一次启动本来就会执行全部初始化。
只有"让已经跑过初始化的板子再跑一次"这个场景才需要删标记。

## 一个安全边界

重新执行 `board-init` 时，如果 SARADC 读不出板型，脚本会在拒绝分支直接退出
（`board-init: ERROR no dtb/uenv selected for soc=..., refuse to touch /boot`），
**不会动 `/boot` 下的任何文件**。所以这个操作是安全的，最坏结果是"没换 dtb，
板子保持原样"。

## 相关文件

| 文件 | 用途 |
|---|---|
| `scripts/overlay/common/etc/systemd/system/lubancat-board-init.service` | 判板服务单元（含 `ConditionPathExists=!/boot/boot_init`） |
| `scripts/overlay/common/usr/libexec/lubancat/board-init.sh` | 判板脚本（SARADC → dtb/uEnv → 标记 → reboot） |
| `scripts/overlay/lubancat-5/etc/systemd/system/lubancat-firstboot.service` | 首启配置服务单元 |
| `scripts/overlay/lubancat-5/usr/libexec/lubancat/firstboot.sh` | machine-id / 主机名 / SSH 密钥 |
| `scripts/overlay/lubancat-5/usr/libexec/lubancat/growfs-rootfs.sh` | 扩容（幂等，无标记） |
