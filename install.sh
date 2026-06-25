#!/bin/bash

# 颜色定义
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
BLUE='\033[0;34m'
PLAIN='\033[0m'

echo -e "${BLUE}====================================================${PLAIN}"
echo -e "${GREEN}       � 落地机 (节点专用) 全自动静默配置脚本          ${PLAIN}"
echo -e "${BLUE}====================================================${PLAIN}"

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

# 1. 系统更新与基础组件安装
echo -e "${GREEN}[1/8] 正在更新系统软件包并安装基础组件...${PLAIN}"
if [[ "${RELEASE}" == "centos" ]]; then
    yum makecache && yum update -y
    yum install -y curl wget tar unzip zip jq socat git
else
    apt-get update && apt-get upgrade -y
    apt-get install -y curl wget tar unzip zip jq socat git ca-certificates
fi

# 2. 设置时区为亚洲/上海
echo -e "${GREEN}[2/8] 正在修改时区为 亚洲/上海 (CST)...${PLAIN}"
timedatectl set-timezone Asia/Shanghai
echo -e "${BLUE}当前系统时间：$(date -R)${PLAIN}"

# 3. 关闭防火墙与 SELinux
echo -e "${GREEN}[3/8] 正在关闭系统防火墙与安全策略...${PLAIN}"
if [[ "${RELEASE}" == "centos" ]]; then
    systemctl stop firewalld && systemctl disable firewalld
    [ -f /etc/selinux/config ] && sed -i 's/SELINUX=.*/SELINUX=disabled/g' /etc/selinux/config && setenforce 0 2>/dev/null
else
    command -v ufw >/dev/null 2>&1 && ufw disable
fi

# 4. 开启自带 BBR 加速
echo -e "${GREEN}[4/8] 正在检查并开启系统自带 BBR 加速...${PLAIN}"
if sysctl net.ipv4.tcp_congestion_control | grep -q "bbr"; then
    echo -e "${YELLOW}BBR 已经处于运行状态。${PLAIN}"
else
    echo "net.core.default_qdisc=fq" >> /etc/sysctl.conf
    echo "net.ipv4.tcp_congestion_control=bbr" >> /etc/sysctl.conf
    sysctl -p >/dev/null 2>&1
    echo -e "${GREEN}BBR 加速开启成功！${PLAIN}"
fi

# 5. 修改 MTU 为 1400 (动态匹配所有物理网卡)
echo -e "${GREEN}[5/8] 正在扫描系统物理网卡并修改 MTU 为 1400...${PLAIN}"
interfaces=$(ip -o link show | awk -F': ' '{print $2}' | grep -v 'lo')
for iface in $interfaces; do
    ip link set dev "$iface" mtu 1400 2>/dev/null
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

# 6. 彻底禁用 IPv6
echo -e "${GREEN}[6/8] 正在通过内核参数禁用系统 IPv6...${PLAIN}"
sed -i '/net.ipv6.conf/d' /etc/sysctl.conf
echo "net.ipv6.conf.all.disable_ipv6 = 1" >> /etc/sysctl.conf
echo "net.ipv6.conf.default.disable_ipv6 = 1" >> /etc/sysctl.conf
echo "net.ipv6.conf.lo.disable_ipv6 = 1" >> /etc/sysctl.conf
sysctl -p >/dev/null 2>&1
if [ -f /etc/hosts ]; then
    sed -i 's/^::1/#::1/g' /etc/hosts
fi

# 7. 节点高并发系统参数调优 (修改 limits.conf 和 sysctl.conf)
echo -e "${GREEN}[7/8] 正在进行高并发网络内核与文件句柄优化...${PLAIN}"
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

# 8. 后端部署安装
echo -e "${GREEN}[8/8] 正在拉取后端节点安装程序...${PLAIN}"

# ========================================================
# � 提示：你可以根据个人习惯，保留或注释掉下方不需要的后端脚本
# ========================================================

# 方案 A：默认拉取并安装 XrayR
echo -e "${YELLOW}开始执行 XrayR 安装...${PLAIN}"
bash <(curl -Ls https://raw.githubusercontent.com/kispers/XrayR-script/master/install.sh) && bash install.sh

#方案 B：如果要默认改用 V2bX，可以取消下方注释，并将上方 XrayR 注释掉
echo -e "${YELLOW}开始执行 V2bX 安装...${PLAIN}"
wget -N https://raw.githubusercontent.com/wyx2685/V2bX-script/master/install.sh && bash install.sh

echo -e "${BLUE}====================================================${PLAIN}"
echo -e "${GREEN} � 落地机环境初始化、网络高并发优化及后端下载已全部完成！${PLAIN}"
echo -e "${YELLOW} 提示：高并发文件句柄(limits)限制需要断开当前 SSH 终端重新连接后生效。${PLAIN}"
echo -e "${BLUE}====================================================${PLAIN}"