# RDK X5 network boot: TFTP Image/DTB + NFS rootfs, fallback to SD boot.scr.sd.

echo "Netboot script devtype:${devtype} devnum:${devnum} devplist:${devplist} prefix:${prefix}"

env exists devtype || setenv devtype mmc
env exists devnum || setenv devnum 1
env exists devplist || setenv devplist 2
env exists prefix || setenv prefix /boot/

imagefile="Image"

if test "${soc}" = "x5"; then
setenv fdtfile "@PRIMARY_DTB@";
setenv uart_baudrate "115200";

if test "${hb_board_id}" = "0x0201"; then setenv fdtfile "x5-evb-lp4-1_a.dtb"; fi
if test "${hb_board_id}" = "0x0202"; then setenv fdtfile "x5-evb-lp4-1_b.dtb"; fi
if test "${hb_board_id}" = "0x0203"; then setenv fdtfile "x5-evb-lp4-v1p2.dtb"; fi
if test "${hb_board_id}" = "0x0204"; then setenv fdtfile "x5-evb-lp4-v1p3.dtb"; fi
if test "${hb_board_id}" = "0x0301"; then setenv fdtfile "x5-rdk.dtb"; fi
if test "${hb_board_id}" = "0x0302"; then setenv fdtfile "x5-rdk-v1p0.dtb"; fi
if test "${hb_board_id}" = "0x0501"; then setenv fdtfile "x5-md-v0p1.dtb"; fi
if test "${hb_board_id}" = "0x0502"; then setenv fdtfile "x5-md-v0p2.dtb"; setenv uart_baudrate "921600"; fi
if test "${hb_board_id}" = "0x0503"; then setenv fdtfile "x5-md-v0p2.dtb"; setenv uart_baudrate "921600"; fi
if test "${hb_board_id}" = "0x0504"; then setenv fdtfile "x5-md-v0p2.dtb"; setenv uart_baudrate "921600"; fi
if test "${hb_board_id}" = "0x0505"; then setenv fdtfile "x5-md-v0p2.dtb"; setenv uart_baudrate "921600"; fi
if test "${hb_board_id}" = "0x0506"; then setenv fdtfile "x5-md-v1p2.dtb"; setenv uart_baudrate "921600"; fi
;fi

if env exists ethaddr; then
    echo "Using board ethaddr ${ethaddr}"
else
    setenv ethaddr @NETBOOT_ETHADDR@
fi

# U-Boot address for TFTP only; kernel IP comes from @IP_ARG@ below.
if test "@UBOOT_USE_DHCP@" = "1"; then
    if dhcp; then
        echo "U-Boot DHCP ok: ipaddr=${ipaddr}"
    else
        echo "U-Boot DHCP failed, using static IP @UBOOT_IP@"
        setenv ipaddr @UBOOT_IP@
        setenv netmask @NETMASK@
        setenv gatewayip @GATEWAY_IP@
    fi
else
    setenv ipaddr @UBOOT_IP@
    setenv netmask @NETMASK@
    setenv gatewayip @GATEWAY_IP@
fi
setenv serverip @SERVER_IP@
setenv tftpblocksize 1468

flash_partitions="mtdparts=spi7.0:0x700000@0x0(miniboot),0x180000@0x700000(ubootenv)"
setenv netboot_nfsroot "@SERVER_IP@:@NFS_ROOT_PATH@,nfsvers=3,proto=tcp,port=2049,mountport=20048,mountproto=tcp,nolock,rsize=32768,wsize=32768,addr=@SERVER_IP@"

# Load DTB and overlays before kernel: vendor dtoverlay uses kernel_addr_r as scratch
setenv netboot_have_fdt 0
if tftp ${fdt_addr_r} hobot/${fdtfile}; then
    setenv netboot_have_fdt 1
else
    if ext4load ${devtype} ${devnum}:${devplist} ${fdt_addr_r} ${prefix}hobot/${fdtfile}; then
        setenv netboot_have_fdt 1
    fi
fi

if test "${netboot_have_fdt}" = "1"; then
    if test -e ${devtype} ${devnum}:${devplist} ${prefix}config.txt; then
        dtoverlay ${fdt_addr_r} 0x85000000 ${prefix}config.txt 0x85800000
        setpin ${prefix}config.txt 0x85800000
    fi
    if tftp ${kernel_addr_r} ${imagefile}; then
        setenv bootargs "console=tty1 console=ttyS0,${uart_baudrate} rootfstype=nfs root=/dev/nfs nfsroot=${netboot_nfsroot} rw @IP_ARG@ ${flash_partitions} hobotboot.reason=${reset_reason} loglevel=7"
        echo "Booting NFS rootfs: ${netboot_nfsroot}"
        echo "Kernel bootargs: ${bootargs}"
        booti ${kernel_addr_r} - ${fdt_addr_r}
        echo "booti returned; falling back to SD boot"
    fi
fi

echo "Falling back to SD boot.scr.sd"
if load ${devtype} ${devnum}:${devplist} ${scriptaddr} ${prefix}boot.scr.sd; then
    source ${scriptaddr}
fi
echo "SD fallback unavailable; running distro_bootcmd"
run distro_bootcmd
