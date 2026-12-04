#!/bin/bash
set -e
set -x

__usage="
Usage: build_boot [OPTIONS]
Build openEuler SBCs boot image.
The target boot.img will be generated in the build folder of the directory where the build_boot.sh script is located.

Options: 
  --board BOARD_CONFIG                  Required! The config of target board in the boards folder, which defaults to firefly-rk3399.
  -b, --branch KERNEL_BRANCH            The branch name of kernel source's repository, which defaults to openEuler-20.03-LTS.
  -k, --kernel KERNEL_URL               Required! The URL of kernel source's repository.
  -c, --config KERNEL_DEFCONFIG         The name/path of defconfig file when compiling kernel, which defaults to openeuler_rockchip_defconfig.
  --cores N                             The number of cpu cores to be used during making.
  -h, --help                            Show command help.
"

help()
{
    echo "$__usage"
    exit $1
}

default_param() {
    workdir=${cur_dir}/build
    branch=openEuler-20.03-LTS
    default_defconfig=openeuler_rockchip_defconfig
    board=firefly-rk3399
    dtb_name=rk3399-firefly
    platform=rockchip
    kernel_url="https://atomgit.com/openeuler/rockchip-kernel.git"
    boot_dir=${workdir}/boot
    extboot_dir=${workdir}/extboot
    boot_fs=${boot_fs:-ext2}
    log_dir=${workdir}/log
    make_cores=$(nproc)
}

local_param(){
    if [ -f ${workdir}/.param ]; then
        branch=$(cat ${workdir}/.param | grep branch)
        branch=${branch:7}

        default_defconfig=$(cat ${workdir}/.param | grep default_defconfig)
        default_defconfig=${default_defconfig:18}

        board=$(cat ${workdir}/.param | grep board)
        board=${board:6}

        kernel_url=$(cat ${workdir}/.param | grep kernel_url)
        kernel_url=${kernel_url:11}
    fi
}

parseargs()
{
    if [ "x$#" == "x0" ]; then
        return 0
    fi

    while [ "x$#" != "x0" ];
    do
        if [ "x$1" == "x-h" -o "x$1" == "x--help" ]; then
            return 1
        elif [ "x$1" == "x" ]; then
            shift
        elif [ "x$1" == "x--board" ]; then
            board=`echo $2`
            shift
            shift
        elif [ "x$1" == "x-b" -o "x$1" == "x--branch" ]; then
            branch=`echo $2`
            shift
            shift
        elif [ "x$1" == "x-c" -o "x$1" == "x--config" ]; then
            default_defconfig=`echo $2`
            shift
            shift
        elif [ "x$1" == "x-k" -o "x$1" == "x--kernel" ]; then
            kernel_url=`echo $2`
            shift
            shift
        elif [ "x$1" == "x--cores" ]; then
            make_cores=`echo $2`
            shift
            shift
        elif [ "x$1" == "x--stage" ]; then
            boot_stage=`echo $2`
            shift
            shift
        else
            echo `date` - ERROR, UNKNOWN params "$@"
            return 2
        fi
    done
}

buildid=$(date +%Y%m%d%H%M%S)
builddate=${buildid:0:8}

ERROR(){
    echo `date` - ERROR, $* | tee -a ${log_dir}/${builddate}.log
}

LOG(){
    echo `date` - INFO, $* | tee -a ${log_dir}/${builddate}.log
}

LOSETUP_D_IMG(){
    set +e
    if [ -d ${workdir}/boot_emmc ]; then
        if grep -q "${workdir}/boot_emmc " /proc/mounts ; then
            umount ${workdir}/boot_emmc
        fi
    fi
    if [ -d ${workdir}/boot_emmc ]; then
        rm -rf ${workdir}/boot_emmc
    fi
    set -e
}

clone_and_check_kernel_source() {
    pushd ${workdir}
    if [ -d kernel ]; then
        if [ -f ${workdir}/.param_last ]; then
            last_branch=$(cat ${workdir}/.param_last | grep branch)
            last_branch=${last_branch:7}

            last_default_defconfig=$(cat ${workdir}/.param_last | grep default_defconfig)
            last_default_defconfig=${last_default_defconfig:18}

            last_platform_name=$(cat ${workdir}/.param_last | grep platform)
            last_platform_name=${last_platform_name:9}

            last_kernel_url=$(cat ${workdir}/.param_last | grep kernel_url)
            last_kernel_url=${last_kernel_url:11}

            pushd ${workdir}/kernel
            git remote -v update
            lastest_kernel_version=$(git rev-parse @{u})
            local_kernel_version=$(git rev-parse @)
            popd

            # dtb_name 变化不需要重编内核：mk_extboot 每次都会从内核树重新拷 dtb。
            # 留在判据里会退化成"换块板就 rm -rf kernel 全量重编"（25-30 min）。
            if [[ ${last_branch} != ${branch} || \
            ${last_default_defconfig} != ${default_defconfig} || \
            ${last_kernel_url} != ${kernel_url} || \
            ${lastest_kernel_version} != ${local_kernel_version} ]]; then
                if [ -d ${workdir}/kernel ];then rm -rf ${workdir}/kernel; fi
                if [ -d ${workdir}/boot ];then rm -rf ${workdir}/boot; fi
                if [ -f ${workdir}/boot.img ];then rm ${workdir}/boot.img; fi
                git clone --depth=1 -b $branch $kernel_url kernel
                LOG "clone kernel source done."
            fi
        fi
    else
        git clone --depth=1 -b $branch $kernel_url kernel
        LOG "clone kernel source done."
    fi
    popd
}

make_kernel(){
    LOG "make kernel(${default_defconfig}) begin..."
    kernel_dir_tmp=$1
    pushd "${kernel_dir_tmp}"

    if [ -f ${cur_dir}/configs/common/${kernel_defconfig} ];then
        LOG "use local kernel defconfig: ${kernel_defconfig}"
        cp ${cur_dir}/configs/common/${kernel_defconfig} arch/arm64/configs
    fi

    if [ -n "${kernel_defconfig}" ]; then
        if [ "x${kernel_defconfig:0:1}" != "x/" ]; then
            if [ ! -f arch/arm64/configs/${kernel_defconfig} ]; then
                ERROR "config file ${kernel_defconfig} can not be found in kernel source".
                exit 2
            fi
            kernel_defconfig=arch/arm64/configs/${kernel_defconfig}
        fi
    fi

    make distclean
    kernel_ver=""
    if [ "x${board}" == "xraspberrypi" ]; then
        kernel_ver=$(awk '/^VERSION = / {v=$3} /^PATCHLEVEL = / {p=$3} /^SUBLEVEL = / {s=$3} /^EXTRAVERSION = / {e=$3} END {print v"."p"."s (e ? "-" e : "") "+"}' Makefile)
        if [ -z "${kernel_defconfig}" ]; then
            if [ "x${branch}" == "xOLK-6.6" ]; then
                make ARCH=arm64 -j${make_cores} O=output/v8 bcm2711_defconfig
                make ARCH=arm64 -j${make_cores} O=output/v8 KERNELRELEASE=${kernel_ver}-v8

                make ARCH=arm64 -j${make_cores} O=output/2712 bcm2712_defconfig
                make ARCH=arm64 -j${make_cores} O=output/2712 KERNELRELEASE=${kernel_ver}-2712

                cp output/2712/arch/arm64/boot/Image arch/arm64/boot/Image
                cp output/2712/arch/arm64/boot/dts/${platform}/${dtb_name}.dtb arch/arm64/boot/dts/${platform}/${dtb_name}.dtb
                LOG "make kernel(bcm2711_defconfig, bcm2712_defconfig) for Raspberry Pi end."
                return
            else
                kernel_defconfig="arch/arm64/configs/bcm2711_defconfig"
            fi
        fi
    fi

    cp ${kernel_defconfig} .config
    # GCC 13 对老的 Rockchip WLAN 驱动（rtl8821cu 等）会报
    # -Werror=stringop-overread / stringop-overflow / array-bounds 误报，
    # 配合 defconfig 里的 CONFIG_WERROR=y 会让整棵内核编不过（rk3576 全量编译实测）。
    # 只关这几个子警告，其余 -Werror 仍然生效。
    export KCFLAGS="${KCFLAGS:-} -Wno-error=stringop-overread -Wno-error=stringop-overflow -Wno-error=array-bounds"

    make ARCH=arm64 olddefconfig
    kernel_defconfig=${kernel_defconfig##*/}
    make ARCH=arm64 -j${make_cores}
    LOG "make kernel(${default_defconfig}) end."
    popd
}

install_kernel() {
    if [ ! -f ${workdir}/kernel/arch/arm64/boot/Image ]; then
        ERROR "kernel Image can not be found!"
        exit 2
    else
        LOG "make kernel done."
    fi
    if [ -d ${workdir}/kernel/kernel-modules ];then rm -rf ${workdir}/kernel/kernel-modules; fi
    if [ -d ${boot_dir} ];then rm -rf ${boot_dir}; fi
    mkdir -p ${boot_dir}
    mkdir -p ${workdir}/kernel/kernel-modules
    pushd ${workdir}/kernel

    if [ "x${board}" == "xraspberrypi" ]; then
        mkdir -p ${boot_dir}/overlays
        if [ -z "${kernel_defconfig}" ] && [ "x${branch}" == "xOLK-6.6" ]; then
            rpi_version=("v8" "2712")
            for rpi in "${rpi_version[@]}"; do
                pushd output/${rpi}
                make ARCH=arm64 -j${make_cores} modules_install INSTALL_MOD_PATH=${workdir}/kernel/kernel-modules
                cp arch/arm64/boot/Image ${boot_dir}/Image-${rpi}
                cp .config ${boot_dir}/config-${rpi}
                cp System.map ${boot_dir}/System.map-${rpi}
                popd
            done
            mv ${boot_dir}/Image-v8 ${boot_dir}/kernel8.img
            mv ${boot_dir}/Image-2712 ${boot_dir}/kernel_2712.img
            cp output/2712/arch/arm64/boot/dts/${platform}/*.dtb ${boot_dir}
            cp output/2712/arch/arm64/boot/dts/overlays/*.dtb* ${boot_dir}/overlays/
        else
            make ARCH=arm64 -j${make_cores} modules_install INSTALL_MOD_PATH=${workdir}/kernel/kernel-modules
            cp arch/arm64/boot/Image ${boot_dir}/kernel8.img
            cp .config ${boot_dir}/config
            cp System.map ${boot_dir}/System.map
            cp arch/arm64/boot/dts/${platform}/*.dtb ${boot_dir}
            cp arch/arm64/boot/dts/overlays/*.dtb* ${boot_dir}/overlays/
        fi
    else
        make ARCH=arm64 install INSTALL_PATH=${boot_dir}
        make ARCH=arm64 -j${make_cores} modules_install INSTALL_MOD_PATH=${workdir}/kernel/kernel-modules
        cp arch/arm64/boot/Image ${boot_dir}
        cp arch/arm64/boot/dts/${platform}/*.dtb ${boot_dir}
    fi
    rm -rf ${workdir}/kernel/kernel-modules/lib/modules/*/source ${workdir}/kernel/kernel-modules/lib/modules/*/build
    LOG "prepare kernel done."
    popd
}

mk_extboot() {
    # 组装 Rockchip extboot 布局：boot.scr + uEnv/ + dtb/ + dtb/overlay/
    LOG "start assemble extboot dir..."
    kernelrelease=$(make -s -C ${workdir}/kernel kernelrelease)
    [ -n "${kernelrelease}" ] || { ERROR "get kernelrelease failed"; exit 2; }

    rm -rf ${extboot_dir}
    mkdir -p ${extboot_dir}/dtb/overlay ${extboot_dir}/uEnv ${extboot_dir}/extlinux

    pushd ${workdir}/kernel >/dev/null
    cp arch/arm64/boot/Image ${extboot_dir}/Image-${kernelrelease}
    # 不再额外拷一份 /Image：boot.cmd 已改为优先 /Image-<uname_r>（与厂商一致），
    # 多拷一份会让 43 MB 的内核在 boot 分区里存两遍（256 MB 分区占掉 1/3），
    # 而且 /Image 永远存在会让 uname_r 机制彻底失效（改 uEnv 切不了内核）。
    cp System.map            ${extboot_dir}/System.map-${kernelrelease}
    cp .config               ${extboot_dir}/config-${kernelrelease}
    # rk-kernel.dtb 用「同 SoC 家族的 generic dtb」，而不是本板 dtb。
    # 原因：board-init 是用户态服务，只有系统能起来它才会跑；如果初始 dtb 描述的是
    # 另一块板（换板就卡在 CPU/外设上），board-init 永远没机会把 dtb 换成正确的。
    # 用 generic 先起来 → board-init 读 SARADC 判定实板 → ln -sf 覆盖 rk-kernel.dtb → 重启生效。
    # 这样一份镜像能在同一 SoC 家族内所有板子上开机（rk3588: Cat-5/4/4IO/各 IO 变体）。
    init_dtb="${dtb_name}.dtb"
    if [ "${extboot_generic_first:-0}" = 1 ] && [ -n "${extboot_generic_dtb}" ] && \
       [ -f "arch/arm64/boot/dts/${platform}/${extboot_generic_dtb}" ]; then
        init_dtb="${extboot_generic_dtb}"
        LOG "initial rk-kernel.dtb = ${init_dtb} (generic; board-init will switch to the real board dtb)"
    fi
    cp "arch/arm64/boot/dts/${platform}/${init_dtb}" ${extboot_dir}/rk-kernel.dtb
    cp arch/arm64/boot/dts/${platform}/*.dtb            ${extboot_dir}/dtb/
    cp arch/arm64/boot/dts/${platform}/overlay/*.dtbo   ${extboot_dir}/dtb/overlay/ 2>/dev/null || true
    # dtbo 是 u-boot dtfile 的输入。原本只有 `|| true`，一个都没编出来时会静默放过，
    # 直到板子上发现 overlay 没生效（排查成本极高）。这里补计数断言。
    dtbo_cnt=$(ls ${extboot_dir}/dtb/overlay/*.dtbo 2>/dev/null | wc -l)
    [ "${dtbo_cnt}" -gt 0 ] || { ERROR "no dtbo under arch/arm64/boot/dts/${platform}/overlay/"; exit 2; }
    popd >/dev/null

    # uEnv 展平到 /uEnv/（与 BSP 一致，保证 uEnv.txt 同目录相对软链可用）
    cp ${workdir}/kernel/arch/arm64/boot/dts/${platform}/uEnv/*.txt ${extboot_dir}/uEnv/ 2>/dev/null || true
    cp ${workdir}/kernel/arch/arm64/boot/dts/${platform}/uEnv/${soc_name}/*.txt ${extboot_dir}/uEnv/ 2>/dev/null || true
    [ -f ${extboot_dir}/uEnv/uEnv.txt ] || { ERROR "uEnv.txt not found in kernel tree"; exit 2; }
    for f in ${extboot_dir}/uEnv/*.txt; do
        sed -i "s|^uname_r=.*|uname_r=${kernelrelease}|" "$f"
        # uEnv 原本没有 initrd= 行时，上面的替换不会生效；统一先删再插（与 BSP mk-kernel.sh 一致）
        sed -i "/^initrd=/d" "$f"
        # initrd 版本化：uEnv 里写 initrd-<kver>，与 Image-<kver> 成对。
        # 否则回滚时"旧 Image + 新 initrd"会因 /lib/modules 路径对不上而挂不住根。
        sed -i "/^uname_r=/a initrd=initrd-${kernelrelease}" "$f"
        # cmdline 里补 root= 占位，由 build_boot/gen_image 统一替换成真实 ext4 UUID
        # rd.shell：挂根失败时落到 initramfs 救援 shell，便于串口现场定位
        sed -i "s|^cmdline=\"\(.*\)\"|cmdline=\"\1 root=UUID=614e0000-0000-4b53-8000-1d28000054a9 rd.shell\"|" "$f"
        # size：dtfile 把它当 uEnv.txt 的文本长度去 malloc（见 boot.cmd 第 8 步注释）。
        # 模板里的 0x1000000（16 MiB）是个陷阱值，拿不到连续堆就静默跳过全部 overlay。
        sed -i "s|^size=.*|size=0x8000|" "$f"
        # gsdt 自动探测屏幕：厂商默认 1，我们默认 0。
        # boot.cmd 已移植该逻辑（第 9 步），置 1 即可生效；默认 0 是为了不改现有行为
        # （无屏的板子上避免 i2c 扫描噪声，且该路径尚未实机验证过亮屏）。
        sed -i "s|^enable_gsdt_auto_load=.*|enable_gsdt_auto_load=0|" "$f"
    done

    # uEnv.txt 同理用家族通用那份（已是 patch 过的副本），board-init 判定后覆盖成实板 uEnv
    if [ "${extboot_generic_first:-0}" = 1 ] && [ -n "${extboot_generic_uenv}" ] && \
       [ -f ${extboot_dir}/uEnv/${extboot_generic_uenv} ]; then
        cp ${extboot_dir}/uEnv/${extboot_generic_uenv} ${extboot_dir}/uEnv/uEnv.txt
        LOG "initial uEnv.txt = ${extboot_generic_uenv} (generic)"
    fi

    cp ${cur_dir}/configs/common/boot.cmd ${extboot_dir}/boot.cmd
    mkimage -C none -A arm64 -T script -d ${extboot_dir}/boot.cmd ${extboot_dir}/boot.scr >/dev/null
    cp ${boot_dir}/initrd.img ${extboot_dir}/initrd.img 2>/dev/null || true
    # 版本化副本进 extboot：内核 rpm 打包时从这里取，boot 分区里也留一份与 Image-<kver> 配对。
    # 同时保留 initrd.img（老镜像的 uEnv 写的是它，boot.cmd 的第二三级回退也用它）。
    # 版本化副本：内核 rpm 的载荷来源，也让 boot 分区里 initrd 与 Image-<kver> 成对
    #（回滚时旧内核要拿到自己那份 initrd，dracut 产出的 initrd 依赖 /lib/modules/<ver>）
    if [ -s ${boot_dir}/initrd.img ]; then
        cp -f ${boot_dir}/initrd.img ${extboot_dir}/initrd-${kernelrelease}
        LOG "initrd 版本化: initrd-${kernelrelease} ($(du -h ${extboot_dir}/initrd-${kernelrelease} | cut -f1))"
    fi
    cp -a ${boot_dir}/extlinux ${extboot_dir}/ 2>/dev/null || true
    # extlinux 是 boot.scr 丢失时的兜底路径。模板里写的是 /Image（非 extboot 布局
    # 只有这个文件），extboot 下要改成版本化名字 —— 否则删掉 /Image 之后这条兜底就断了。
    if [ -f ${extboot_dir}/extlinux/extlinux.conf ]; then
        sed -i "s|^\([[:space:]]*kernel[[:space:]]\+\)/Image[[:space:]]*$|\1/Image-${kernelrelease}|" \
            ${extboot_dir}/extlinux/extlinux.conf
    fi

    LOG "extboot dir ready: Image-${kernelrelease}, $(ls ${extboot_dir}/dtb/*.dtb | wc -l) dtb, $(ls ${extboot_dir}/dtb/overlay/*.dtbo 2>/dev/null | wc -l) dtbo, $(ls ${extboot_dir}/uEnv/*.txt | wc -l) uEnv"
}

mk_boot() {
    LOG "start make bootimg..."
    if [ "x${board}" != "xraspberrypi" ]; then

        # initrd 必须是目标架构(aarch64)。本脚本运行在 x86_64 构建容器里，直接执行
        # dracut 会把容器的 x86-64 用户态打进 initramfs，板卡执行 /init 报 ENOEXEC(-8)。
        # 因此优先使用调用方预置的 initrd.img，否则从 aarch64 rootfs.img 内生成。
        mkdir -p ${boot_dir}
        if [ -s ${boot_dir}/initrd.img ]; then
            LOG "use provided initrd: $(ls -lh ${boot_dir}/initrd.img | awk '{print $5}')"
        elif [ -f ${workdir}/rootfs.img ]; then
            LOG "start gen aarch64 initrd from rootfs.img..."
            bash ${cur_dir}/mk_initrd.sh --rootfs ${workdir}/rootfs.img \
                --output ${boot_dir}/initrd.img || { ERROR "gen initrd failed"; exit 2; }
            LOG "gen initrd done."
        else
            ERROR "initrd.img missing and rootfs.img absent; run build_rootfs.sh first (host dracut would build an unusable x86 initramfs)"
            exit 2
        fi

        # 版本化副本在 mk_extboot() 里做：kernelrelease 只在那里赋值，
        # 这个函数（mk_boot）里它是空的 —— 曾因此在 boot_dir 生成过一个名为 "initrd-" 的空名文件。

        LOG "gen extlinux config for $dtb_name"
        if [ "${platform}" == "rockchip" ];then
            bootargs=${rockchip_bootargs}
        elif [ "${platform}" == "phytium" ];then
            bootargs=${phytium_bootargs}
        elif [ "${platform}" == "allwinner" ];then
            bootargs=${allwinner_bootargs}
        elif [ "${platform}" == "amlogic" ];then
            bootargs=${amlogic_bootargs}
        elif [ "${platform}" == "cix" ];then
            bootargs=${cix_bootargs}
        else
            echo "Unsupported platform"
            exit 2
        fi

        if [ "x${bootmode}" == "xextlinux" ] || [ "x${bootmode}" == "xextboot" ]; then
            mkdir -p ${boot_dir}/extlinux
            cp ${cur_dir}/configs/common/extlinux.conf ${boot_dir}/extlinux
            sed -i "s|BOOTARGS|${bootargs}|g" ${boot_dir}/extlinux/extlinux.conf
            if [ "x${bootmode}" == "xextboot" ]; then
                # 兜底路径的 fdt 指向 dtb/ 子目录，与 extboot 布局一致。
                # 用 generic dtb（不是本板 dtb）：extlinux 只是 boot.scr 丢失时的兜底，
                # 写死板型会让"一份镜像通吃同族"在这条兜底路径上失效 ——
                # 把 4IO 的镜像插到 Cat-5、又恰好 boot.scr 损坏时，会拿 4io 的树起 Cat-5。
                extlinux_dtb="dtb/${dtb_name}.dtb"
                if [ "${extboot_generic_first:-0}" = 1 ] && [ -n "${extboot_generic_dtb}" ]; then
                    extlinux_dtb="dtb/${extboot_generic_dtb}"
                fi
                sed -i "s|DEVICETREE|${extlinux_dtb}|g" ${boot_dir}/extlinux/extlinux.conf
                LOG "extlinux fallback fdt = ${extlinux_dtb}"
            else
                sed -i "s|DEVICETREE|${dtb_name}.dtb|g" ${boot_dir}/extlinux/extlinux.conf
            fi
            LOG "gen extlinux config done."
        elif [ "x${bootmode}" == "xgrub" ]; then
            echo ${bootargs} \
            >> ${boot_dir}/grub-cmdline.txt
            LOG "save grub cmdline done."
        else
            echo "Unsupported bootmode"
            exit 2
        fi
        
        if [ "x${bootmode}" == "xextboot" ]; then
            mk_extboot
        fi

    fi

    if [ "x${bootmode}" == "xextboot" ] && [ "x${board}" != "xraspberrypi" ]; then
        # ext2 + mkfs -d 直接灌注，保留符号链接/权限，免 mount
        LOG "pack extboot image (ext2, ${boot_size}MiB)..."
        rm -f ${workdir}/boot.img
        truncate -s ${boot_size}M ${workdir}/boot.img
        # 固定 boot 分区 UUID：rootfs 的 /etc/fstab 用它挂 /boot。
        # 不能用 LABEL=boot —— SD 卡与板载 eMMC（或另一套系统）的 boot 分区 label 相同，
        # systemd 按设备顺序会命中 mmcblk0p2（eMMC），SD 启动时 /boot 就挂错盘。
        # 必须与 scripts/build_rootfs.sh 里的 boot_fs_uuid 一致。
        boot_fs_uuid=${boot_fs_uuid:-b0070000-0000-4f00-8000-6c7562616e63}
        mkfs.ext2 -F -L boot -U "${boot_fs_uuid}" -d ${extboot_dir} ${workdir}/boot.img >/dev/null
    else
        dd if=/dev/zero of=${workdir}/boot.img bs=1M count=${boot_size} status=progress
        mkfs.vfat -n boot ${workdir}/boot.img
        if [ -d ${workdir}/boot_emmc ];then rm -rf ${workdir}/boot_emmc; fi
        mkdir ${workdir}/boot_emmc
        mount ${workdir}/boot.img ${workdir}/boot_emmc/
        cp -r ${boot_dir}/* ${workdir}/boot_emmc/
        umount ${workdir}/boot.img
        rmdir ${workdir}/boot_emmc
    fi

    if [ -f ${workdir}/boot.img ]; then
        LOG "make boot image done."
    else
        ERROR "make boot image failed!"
        exit 2
    fi

    LOG "clean boot directory."
    rm -rf ${boot_dir}
}

kernel_defconfig=""
boot_stage=all      # all | kernel | bootimg（由 build.sh 分两次调用）
cur_dir=$(cd $(dirname $0);pwd)

default_param
local_param
parseargs "$@" || help $?

source ${cur_dir}/boards/${board}.conf

# console 与 uEnv 的 cmdline 保持一致：Rockchip 的 fiq-debugger 是 ttyFIQ0，
# 而 ttyS2 被 fiq_debugger 占着（早期用 ttyS2 时串口只能看到 U-Boot 阶段）。
# tty1 一起带上，HDMI/DP 上才有内核日志与 tty 文本。
rockchip_bootargs="earlyprintk console=ttyFIQ0 console=tty1 consoleblank=0 loglevel=7 rw root=UUID=614e0000-0000-4b53-8000-1d28000054a9 rootfstype=ext4 init=/sbin/init rootwait"
phytium_bootargs="console=ttyAMA1,115200 earlycon=pl011,0x2800d000 rw root=UUID=614e0000-0000-4b53-8000-1d28000054a9 rootfstype=ext4 rootwait cma=256m"
allwinner_bootargs="console=tty0 console=ttyS0,115200 rw root=UUID=614e0000-0000-4b53-8000-1d28000054a9 rootfstype=ext4 rootwait earlycon clk_gnore_unused"
amlogic_bootargs="console=ttyAML0,115200 console=tty1 consoleblank=0 root=UUID=614e0000-0000-4b53-8000-1d28000054a9 rootwait rootfstype=ext4 splash=verbose coherent_pool=2M loglevel=8"
cix_bootargs="root=UUID=614e0000-0000-4b53-8000-1d28000054a9 loglevel=0 acpi=off kasan=off rootwait rw pcie_aspm=off console=tty0 console=ttyAMA2 splash=verbose"

if [ -n "${default_defconfig}" ]; then
    if [ ! -f $default_defconfig ] ; then
        LOG "kernel defconfig is : ${default_defconfig}"
        kernel_defconfig=$default_defconfig
    else
        LOG "use local kernel defconfig..."
        cp $default_defconfig ${workdir}/
        kernel_defconfig=${workdir}/${default_defconfig##*/}
    fi
elif [ "x${board}" != "xraspberrypi" ]; then
    LOG "default_defconfig is missing"
    exit 1
fi

host_arch=$(arch)

if [[ "${host_arch}" == "x86_64" && "${arch}" == "arm64" ]];then
    LOG "You are running this script on a ${host_arch} mechine, use cross compile...."
    export CROSS_COMPILE="${workdir}/openeuler_gcc_arm64le/bin/aarch64-openeuler-linux-gnu-"
else
    LOG "You are running this script on a ${host_arch} mechine, progress...."
fi

if [ ! -d ${workdir} ]; then
    mkdir ${workdir}
fi

if [ ! -d ${log_dir} ];then mkdir -p ${log_dir}; fi
if [ ! -f ${workdir}/.done ];then
    touch ${workdir}/.done
fi
LOG "build boot... (stage=${boot_stage})"

# 内核重编判据：必须包含 System.map。内核编译中断（例如驱动报错）时 Image/dtb 可能是
# 上一轮的残留，只看这两个文件会误判成"已编好"，随后 make install 因缺 System.map 失败。
make_kernel_if_needed() {
    clone_and_check_kernel_source
    if [[ -f ${workdir}/kernel/arch/arm64/boot/dts/${platform}/${dtb_name}.dtb \
       && -f ${workdir}/kernel/arch/arm64/boot/Image \
       && -f ${workdir}/kernel/System.map ]];then
        LOG "kernel is the latest"
    else
        make_kernel ${workdir}/kernel
    fi
}

# ---------- 只编内核：产出 boot_dir 与 kernel-modules，供 rootfs 阶段装模块 ----------
# 拆分原因：initrd 必须 chroot 进 aarch64 rootfs 生成（宿主 dracut 会打出 x86 initramfs），
# 而 rootfs 又要用 kernel-modules，所以真实顺序只能是 内核 -> rootfs -> boot.img。
if [ "x${boot_stage}" == "xkernel" ]; then
    make_kernel_if_needed
    LOSETUP_D_IMG
    install_kernel
    sed -i '/^kernel$/d;/^bootimg$/d' ${workdir}/.done   # 内核变了，旧 boot.img 作废
    echo "kernel" >> ${workdir}/.done
    LOG "kernel stage done: boot_dir 与 kernel-modules 就绪；boot.img 需等 rootfs 之后再打。"
    exit 0
fi

# ---------- 只打 boot.img：要求 kernel 阶段已就绪 ----------
if [ "x${boot_stage}" == "xbootimg" ]; then
    if [ ! -f ${boot_dir}/Image ]; then
        ERROR "boot_dir 缺 Image：先跑 build_boot.sh --stage kernel（见 docs/troubleshooting.md）"
        exit 2
    fi
    trap 'LOSETUP_D_IMG' EXIT
    LOSETUP_D_IMG
    mk_boot
    sed -i '/^bootimg$/d' ${workdir}/.done
    echo "bootimg" >> ${workdir}/.done
    LOG "The boot.img is generated in the ${workdir}."
    exit 0
fi

# ---------- 默认 all：一次跑完（要求 rootfs.img 已存在，否则 mk_boot 会明确报错） ----------
sed -i 's/bootimg//g' ${workdir}/.done

if [ "x${board}" == "xraspberrypi" ] && [ -z "${kernel_url}"  ]; then
    LOG "build an empty boot.img for Raspberry Pi."
    rm -rf ${workdir}/kernel || LOG "remove kernel source."
    dd if=/dev/zero of=${workdir}/boot.img bs=1M count=10 status=progress
    mkfs.vfat -n boot ${workdir}/boot.img
    LOG "The boot.img is generated in the ${workdir}."
    echo "bootimg" >> ${workdir}/.done
    exit 0
fi

make_kernel_if_needed
trap 'LOSETUP_D_IMG' EXIT
LOSETUP_D_IMG
install_kernel
mk_boot
sed -i '/^bootimg$/d;/^kernel$/d' ${workdir}/.done
echo "kernel"  >> ${workdir}/.done
echo "bootimg" >> ${workdir}/.done
LOG "The boot.img is generated in the ${workdir}."
