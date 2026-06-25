#!/bin/bash

# 颜色定义
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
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

# ==================== 网络专项通用优化 ====================

# 优化 MTU 为 1400
set_mtu_1400() {
    echo -e "${GREEN}正在扫描系统网卡并修改 MTU 为 1400...${PLAIN}"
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
    echo -e "${GREEN}==> MTU 1400 配置完成！${PLAIN}"
}

# 彻底关闭 IPv6
disable_ipv6() {
    echo -e "${GREEN}正在通过 sysctl 彻底禁用系统 IPv6...${PLAIN}"
    sed -i '/net.ipv6.conf/d' /etc/sysctl.conf
    echo "net.ipv6.conf.all.disable_ipv6 = 1" >> /etc/sysctl.conf
    echo "net.ipv6.conf.default.disable_ipv6 = 1" >> /etc/sysctl.conf
    echo "net.ipv6.conf.lo.disable_ipv6 = 1" >> /etc/sysctl.conf
    sysctl -p >/dev/null 2>&1
    if [ -f /etc/hosts ]; then
        sed -i 's/^::1/#::1/g' /etc/hosts
    fi
    echo -e "${GREEN}==> IPv6 已成功禁用！${PLAIN}"
}

# ==================== 基础通用功能 ====================

sys_base_init() {
    echo -e "${GREEN}正在进行基础环境优化 (更新、时区、关闭防火墙、BBR)...${PLAIN}"
    if [[ "${RELEASE}" == "centos" ]]; then
        yum makecache && yum update -y
        yum install -y curl wget tar unzip zip jq socat git
    else
        apt-get update && apt-get upgrade -y
        apt-get install -y curl wget tar unzip zip jq socat git ca-certificates
    fi

    timedatectl set-timezone Asia/Shanghai

    if [[ "${RELEASE}" == "centos" ]]; then
        systemctl stop firewalld && systemctl disable firewalld
        [ -f /etc/selinux/config ] && sed -i 's/SELINUX=.*/SELINUX=disabled/g' /etc/selinux/config && setenforce 0 2>/dev/null
    else
        command -v ufw >/dev/null 2>&1 && ufw disable
    fi

    if ! sysctl net.ipv4.tcp_congestion_control | grep -q "bbr"; then
        echo "net.core.default_qdisc=fq" >> /etc/sysctl.conf
        echo "net.ipv4.tcp_congestion_control=bbr" >> /etc/sysctl.conf
        sysctl -p >/dev/null 2>&1
    fi
    echo -e "${GREEN}==> 基础通用优化已完成！${PLAIN}"
    any_key_to_menu
}

add_swap() {
    echo -e "${YELLOW}请输入需要添加的 Swap 大小 (单位 MB，例如 1024 或 2048):${PLAIN}"
    read -r swap_size
    if [[ -z "$swap_size" ]]; then return; fi
    if [ -f /var/swapfile ]; then
        swapoff /var/swapfile && rm -f /var/swapfile
    fi
    dd if=/dev/zero of=/var/swapfile bs=1M count="$swap_size"
    chmod 600 /var/swapfile && mkswap /var/swapfile && swapon /var/swapfile
    grep -q "/var/swapfile" /etc/fstab || echo "/var/swapfile swap swap defaults 0 0" >> /etc/fstab
    echo -e "${GREEN}Swap 虚拟内存添加成功！${PLAIN}"
    any_key_to_menu
}

# ==================== 中转机高并发专项优化 ====================

optimize_haproxy_high_concurrency() {
    echo -e "${GREEN}正在进行中转机高并发内核与系统参数优化...${PLAIN}"
    # limits.conf
    sed -i '/nofile/d' /etc/security/limits.conf
    cat >> /etc/security/limits.conf << EOF
* soft nofile 1000000
* hard nofile 1000000
root soft nofile 1000000
root hard nofile 1000000
haproxy soft nofile 1000000
haproxy hard nofile 1000000
EOF

    if [ -f /etc/systemd/system.conf ]; then
        sed -i 's/#DefaultLimitNOFILE=/DefaultLimitNOFILE=1000000/g' /etc/systemd/system.conf
        sed -i 's/DefaultLimitNOFILE=.*/DefaultLimitNOFILE=1000000/g' /etc/systemd/system.conf
    fi

    # sysctl.conf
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

    # HAProxy.cfg 联动
    if [ -f /etc/haproxy/haproxy.cfg ]; then
        cp /etc/haproxy/haproxy.cfg /etc/haproxy/haproxy.cfg.bak
        sed -i '/maxconn/d' /etc/haproxy/haproxy.cfg
        sed -i '/ulimit-n/d' /etc/haproxy/haproxy.cfg
        sed -i '/global/a \    maxconn 100000\n    ulimit-n 200043' /etc/haproxy/haproxy.cfg
        echo -e "${GREEN}已成功优化现有 HAProxy 配置文件！${PLAIN}"
    fi

    set_mtu_1400
    echo -e "${GREEN}==> 中转机高并发参数优化完毕！(重连终端生效)${PLAIN}"
    any_key_to_menu
}

# ==================== 场景分流菜单 ====================

# 3. 落地机专用菜单
menu_landing() {
    clear
    echo -e "${BLUE}====================================================${PLAIN}"
    echo -e "${GREEN}                � 落地机 (节点机) 专用菜单          ${PLAIN}"
    echo -e "${BLUE}====================================================${PLAIN}"
    echo -e " 1. 一键优化：设置 MTU 为 1400"
    echo -e " 2. 一键优化：关闭并禁用系统 IPv6"
    echo -e " ---"
    echo -e " 3. 安装 XrayR 后端"
    echo -e " 4. 安装 V2bx 后端"
    echo -e " 5. 申请 Acme 证书 (TLS 必备)"
    echo -e " 6. 运行 流媒体解锁测试"
    echo -e " 0. 返回主菜单"
    echo -e "${BLUE}====================================================${PLAIN}"
    echo -n " 请输入数字选择功能: "
    read -r num
    case "$num" in
        1) set_mtu_1400 ;;
        2) disable_ipv6 ;;
        3) wget -N --no-check-certificate https://raw.githubusercontent.com/XrayR-project/XrayR-release/master/install.sh && bash install.sh ;;
        4) wget -N --no-check-certificate https://raw.githubusercontent.com/WyisiNet/V2bX-script/master/install.sh && bash install.sh ;;
        5) 
            echo -e "${YELLOW}请输入你的域名:${PLAIN}"
            read -r my_domain
            curl https://get.acme.sh | sh
            ~/.acme.sh/acme.sh --upgrade --auto-upgrade
            ~/.acme.sh/acme.sh --set-default-ca --server letsencrypt
            ~/.acme.sh/acme.sh --issue -d "$my_domain" --standalone
            ;;
        6) bash <(curl -L -s media.isnic.xyz) ;;
        0) show_menu ;;
        *) echo -e "${RED}输入错误！${PLAIN}" && sleep 1 && menu_landing ;;
    esac
    any_key_to_menu
}

# 4. 中转机专用菜单
menu_relay() {
    clear
    echo -e "${BLUE}====================================================${PLAIN}"
    echo -e "${GREEN}                ⚡ 中转机 (转发机) 专用菜单          ${PLAIN}"
    echo -e "${BLUE}====================================================${PLAIN}"
    echo -e " 1. 核心优化：HAProxy/中转高并发调优 (sysctl/limits/MTU)"
    echo -e " 2. 修改中转机 MTU 为 1400 (单独修改)"
    echo -e " ---"
    echo -e " 3. 安装 HAProxy 转发工具"
    echo -e " 4. 安装 Gost 端口转发 (支持加密隧道)"
    echo -e " 5. 安装 Realm 转发 (极速高性能转发)"
    echo -e " 6. 极速三网网速与延迟测试"
    echo -e " 7. 修改 SSH 默认端口"
    echo -e " 0. 返回主菜单"
    echo -e "${BLUE}====================================================${PLAIN}"
    echo -n " 请输入数字选择功能: "
    read -r num
    case "$num" in
        1) optimize_haproxy_high_concurrency ;;
        2) set_mtu_1400 ;;
        3) 
            if [[ "${RELEASE}" == "centos" ]]; then yum install -y haproxy; else apt-get install -y haproxy; fi
            systemctl enable haproxy
            echo -e "${GREEN}HAProxy 安装完成！配置位于 /etc/haproxy/haproxy.cfg${PLAIN}"
            ;;
        4) bash <(curl -fsSL https://raw.githubusercontent.com/go-gost/gost/master/install.sh) ;;
        5) bash <(curl -L -s https://raw.githubusercontent.com/fscarmen/tools/main/realm.sh) ;;
        6) bash <(curl -L -s https://raw.githubusercontent.com/oooldking/Script/master/superspeed.sh) ;;
        7) 
            echo -e "${YELLOW}请输入你想修改的 SSH 端口号:${PLAIN}"
            read -r ssh_port
            if [[ "$ssh_port" -gt 0 && "$ssh_port" -lt 65536 ]]; then
                sed -i "s/#Port 22/Port $ssh_port/g" /etc/ssh/sshd_config
                sed -i "s/Port .*/Port $ssh_port/g" /etc/ssh/sshd_config
                systemctl restart sshd
                echo -e "${GREEN}SSH 端口已修改为 $ssh_port${PLAIN}"
            fi
            ;;
        0) show_menu ;;
        *) echo -e "${RED}输入错误！${PLAIN}" && sleep 1 && menu_relay ;;
    esac
    any_key_to_menu
}

# ==================== 辅助与主菜单入口 ====================

any_key_to_menu() {
    echo ""
    echo -n "按任意键返回主菜单..."
    read -n 1 -s
    show_menu
}

show_menu() {
    clear
    echo -e "${BLUE}====================================================${PLAIN}"
    echo -e "${GREEN}          Linux 多功能综合运维场景一键脚本            ${PLAIN}"
    echo -e "${BLUE}====================================================${PLAIN}"
    echo -e " 系统检测: ${YELLOW}${RELEASE}${PLAIN}"
    echo -e " ------------------【 基础通用功能 】------------------"
    echo -e " 1. ${BLUE}一键环境初始化${PLAIN} (系统更新/时区/防火墙/自带BBR)"
    echo -e " 2. 添加/调整 ${YELLOW}Swap 虚拟内存${PLAIN}"
    echo -e " ------------------【 场景分类选择 】------------------"
    echo -e " 3. 进入 � ${GREEN}【落地机 (节点) 专用设置】${PLAIN}"
    echo -e " 4. 进入 � ${CYAN}【中转机 (转发) 专用设置】${PLAIN}"
    echo -e " "
    echo -e " 0. 退出脚本"
    echo -e "${BLUE}====================================================${PLAIN}"
    echo -n " 请输入数字选择功能: "
    read -r main_num
    case "$main_num" in
        1) sys_base_init ;;
        2) add_swap ;;
        3) menu_landing ;;
        4) menu_relay ;;
        0) exit 0 ;;
        *) echo -e "${RED}请输入正确的数字！${PLAIN}" && sleep 1 && show_menu ;;
    esac
}

# 脚本运行入口
show_menu