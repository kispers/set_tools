#!/bin/bash

# 颜色定义
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
BLUE='\033[0;34m'
PLAIN='\033[0m'

# 检查是否为 Root 用户
[[ $EUID -ne 0 ]] && echo -e "${RED}错误：必须使用 root 用户运行此脚本！\n${PLAIN}" && exit 1

# 检测系统类型
if [[ -f /etc/redhat-release ]]; then
    RELEASE="centos"
elif cat /etc/issue | grep -Eqi "debian"; then
    RELEASE="debian"
elif cat /etc/issue | grep -Eqi "ubuntu"; then
    RELEASE="ubuntu"
else
    RELEASE="debian"
fi

# ==================== 1. 基础运维与网络优化 ====================

# 系统更新与基础组件安装
sys_update() {
    echo -e "${GREEN}正在更新系统软件包并安装基础组件...${PLAIN}"
    if [[ "${RELEASE}" == "centos" ]]; then
        yum makecache && yum update -y
        yum install -y curl wget tar unzip zip jq socat git
    else
        apt-get update && apt-get upgrade -y
        apt-get install -y curl wget tar unzip zip jq socat git ca-certificates
    fi
    echo -e "${GREEN}系统更新完成！${PLAIN}"
}

# 设置时区为亚洲/上海
set_timezone() {
    echo -e "${GREEN}正在修改时区为 亚洲/上海 (CST)...${PLAIN}"
    timedatectl set-timezone Asia/Shanghai
    echo -e "${GREEN}当前系统时间：$(date -R)${PLAIN}"
}

# 关闭防火墙与 SELinux
disable_firewall() {
    echo -e "${GREEN}正在关闭系统防火墙与安全策略...${PLAIN}"
    if [[ "${RELEASE}" == "centos" ]]; then
        systemctl stop firewalld && systemctl disable firewalld
        [ -f /etc/selinux/config ] && sed -i 's/SELINUX=.*/SELINUX=disabled/g' /etc/selinux/config && setenforce 0 2>/dev/null
    else
        command -v ufw >/dev/null 2>&1 && ufw disable
    fi
    echo -e "${GREEN}防火墙已关闭，放行所有流量。${PLAIN}"
}

# 开启自带 BBR 加速
install_bbr() {
    echo -e "${GREEN}正在开启系统自带 BBR 加速...${PLAIN}"
    if sysctl net.ipv4.tcp_congestion_control | grep -q "bbr"; then
        echo -e "${YELLOW}BBR 已经处于运行状态。${PLAIN}"
    else
        echo "net.core.default_qdisc=fq" >> /etc/sysctl.conf
        echo "net.ipv4.tcp_congestion_control=bbr" >> /etc/sysctl.conf
        sysctl -p >/dev/null 2>&1
        echo -e "${GREEN}BBR 加速开启成功！${PLAIN}"
    fi
}

# 修改 MTU 为 1400 (动态匹配所有物理网卡，防止隧道分片丢包)
set_mtu_1400() {
    echo -e "${GREEN}正在扫描系统物理网卡并修改 MTU 为 1400...${PLAIN}"
    interfaces=$(ip -o link show | awk -F': ' '{print $2}' | grep -v 'lo')
    for iface in $interfaces; do
        ip link set dev "$iface" mtu 1400 2>/dev/null
        echo -e "${GREEN}网卡 $iface MTU 已临时修改为 1400${PLAIN}"
        if [[ "${RELEASE}" == "centos" ]]; then
            if [ -f "/etc/sysconfig/network-scripts/ifcfg-$iface" ]; then
                sed -i '/MTU=/d' "/etc/sysconfig/network-scripts/ifcfg-$iface"
                echo "MTU=1400" >> "/etc/sysconfig/network-scripts/ifcfg-$iface"
            fi
        elif [[ "${RELEASE}" == "ubuntu" || "${RELEASE}" == "debian" ]]; then
            if [ -d "/etc/udev/rules.d" ]; then
                echo "ACTION==\"add\", SUBSYSTEM==\"net\", NAME==\"$iface\", ATTR{mtu}=\"1400\"" > /etc/udev/rules.d/99-mtu-$iface.rules
            fi
        fi
    done
    echo -e "${GREEN}MTU 1400 永久配置完成！${PLAIN}"
}

# 彻底禁用 IPv6 (防止路由绕路或断流)
disable_ipv6() {
    echo -e "${GREEN}正在通过内核参数禁用系统 IPv6...${PLAIN}"
    sed -i '/net.ipv6.conf/d' /etc/sysctl.conf
    echo "net.ipv6.conf.all.disable_ipv6 = 1" >> /etc/sysctl.conf
    echo "net.ipv6.conf.default.disable_ipv6 = 1" >> /etc/sysctl.conf
    echo "net.ipv6.conf.lo.disable_ipv6 = 1" >> /etc/sysctl.conf
    sysctl -p >/dev/null 2>&1
    if [ -f /etc/hosts ]; then
        sed -i 's/^::1/#::1/g' /etc/hosts
    fi
    echo -e "${GREEN}IPv6 禁用成功！${PLAIN}"
}

# 节点高并发系统参数调优 (修改 limits.conf 和 sysctl.conf)
optimize_sys_params() {
    echo -e "${GREEN}正在进行高并发网络内核与系统参数优化...${PLAIN}"
    
    # 1. 突破文件句柄限制 (解禁 fd)
    sed -i '/nofile/d' /etc/security/limits.conf
    cat >> /etc/security/limits.conf << EOF
* soft nofile 1000000
* hard nofile 1000000
root soft nofile 1000000
root hard nofile 1000000
EOF

    if [ -f /etc/systemd/system.conf ]; then
        sed -i 's/#DefaultLimitNOFILE=/DefaultLimitNOFILE=1000000/g' /etc/systemd/system.conf
        sed -i 's/DefaultLimitNOFILE=.*/DefaultLimitNOFILE=1000000/g' /etc/systemd/system.conf
    fi

    # 2. 深度调优内核网络参数
    for param in fs.file-max net.core.somaxconn net.ipv4.tcp_max_syn_backlog net.core.netdev_max_backlog \
                 net.ipv4.tcp_fin_timeout net.ipv4.tcp_tw_reuse net.ipv4.tcp_max_tw_buckets \
                 net.ipv4.ip_local_port_range net.ipv4.tcp_rmem net.ipv4.tcp_wmem net.core.rmem_max net.core.wmem_max; do
        sed -i "/$param/d" /etc/sysctl.conf
    done

    cat >> /etc/sysctl.conf << EOF
fs.file-max = 1000000
net.core.somaxconn = 65535
net.ipv4.tcp_max_syn_backlog = 65535
net.core.netdev_max_backlog = 65535
net.ipv4.tcp_fin_timeout = 15
net.ipv4.tcp_tw_reuse = 1
net.ipv4.tcp_max_tw_buckets = 131072
net.ipv4.ip_local_port_range = 1024 65535
net.ipv4.tcp_rmem = 4096 87380 16777216
net.ipv4.tcp_wmem = 4096 65536 16777216
net.core.rmem_max = 16777216
net.core.wmem_max = 16777216
EOF
    sysctl -p >/dev/null 2>&1
    echo -e "${GREEN}系统高并发参数优化完毕！(重连终端生效)${PLAIN}"
}

# 一键执行所有基础优化组合拳
run_all_optimization() {
    sys_update
    set_timezone
    disable_firewall
    install_bbr
    set_mtu_1400
    disable_ipv6
    optimize_sys_params
    echo -e "${GREEN}==== 落地机环境初始化与硬核网络优化已全部完成！ ====${PLAIN}"
    any_key_to_menu
}

# ==================== 2. 后端及工具安装 ====================

install_xrayr() {
    echo -e "${GREEN}正在下载并安装 XrayR 官方一键脚本...${PLAIN}"
    bash <(curl -Ls https://raw.githubusercontent.com/kispers/XrayR-script/master/install.sh) && bash install.sh
    any_key_to_menu
} 

install_v2bx() {
    echo -e "${GREEN}正在下载并安装 V2bx 官方一键脚本...${PLAIN}"
    wget -N https://raw.githubusercontent.com/wyx2685/V2bX-script/master/install.sh && bash install.sh && bash install.sh
    any_