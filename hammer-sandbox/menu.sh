#!/bin/bash

# [大锤sand-box] 终极运维控制中心
# 模块化子菜单设计，对标 yg 脚本形态

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "$0" 2>/dev/null || readlink "$0" 2>/dev/null || echo "$0")")" && pwd)"
if [[ ! -f "$SCRIPT_DIR/core.sh" ]]; then
    SCRIPT_DIR="/root/hammer-sandbox"
fi
cd "$SCRIPT_DIR"

source ./core.sh
source ./install_sb.sh
source ./config_gen.sh
source ./warp_pool.sh
source ./protocol_manager.sh
source ./hammer_bench.sh
source ./subscription_server.sh

# 颜色
red='\033[31m\033[01m'
green='\033[32m\033[01m'
yellow='\033[33m\033[01m'
blue='\033[36m\033[01m'
plain='\033[0m'

update_stats() {
    detect_os
    get_vps_info
    check_versions
}

# ==================== 状态区 ====================
show_status() {
    echo -e "VPS 状态区:"
    echo -e "系统: ${green}${release}${plain}  架构: ${green}${arch}${plain}  虚拟化: ${green}${virt}${plain}  BBR: ${green}${bbr_status}${plain}"
    echo -e "公网IP: ${yellow}${v4}${plain}  地区: ${blue}${region}${plain}"
    local map_addr=$(get_client_addr)
    if [[ "$map_addr" != "$v4" && -n "$v4" && "$v4" != "None" ]]; then
        echo -e "地址映射: ${yellow}${map_addr}${plain} (客户端连接地址)"
    fi
    echo -e "Sing-Box: $(systemctl is-active hammer-sb >/dev/null 2>&1 && echo -e "${green}Running${plain}" || echo -e "${red}Stopped${plain}")  内核: ${yellow}${local_sb_ver:-未安装}${plain}  最新: ${yellow}${remote_sb_ver:-N/A}${plain}"
    # 协议端口与状态
    local sb_conf="/etc/hammer-sb/config.json"
    if [[ -f "$sb_conf" ]]; then
        local p_vl=$(jq -r '.inbounds[] | select(.tag=="in-vl") | .listen_port // empty' "$sb_conf" 2>/dev/null)
        local p_vm=$(jq -r '.inbounds[] | select(.tag=="in-vm") | .listen_port // empty' "$sb_conf" 2>/dev/null)
        local p_hy=$(jq -r '.inbounds[] | select(.tag=="in-hy") | .listen_port // empty' "$sb_conf" 2>/dev/null)
        local p_tc=$(jq -r '.inbounds[] | select(.tag=="in-tc") | .listen_port // empty' "$sb_conf" 2>/dev/null)
        local p_an=$(jq -r '.inbounds[] | select(.tag=="in-an") | .listen_port // empty' "$sb_conf" 2>/dev/null)
        local vl_st="${green}ON${plain}" vm_st="${green}ON${plain}" hy_st="${green}ON${plain}" tc_st="${green}ON${plain}" an_st="${green}ON${plain}"
        if [[ -f "/etc/hammer-sb/protocols.conf" ]]; then
            [[ "$(grep '^VL=' /etc/hammer-sb/protocols.conf | cut -d= -f2)" == "0" ]] && vl_st="${red}OFF${plain}"
            [[ "$(grep '^VM=' /etc/hammer-sb/protocols.conf | cut -d= -f2)" == "0" ]] && vm_st="${red}OFF${plain}"
            [[ "$(grep '^HY=' /etc/hammer-sb/protocols.conf | cut -d= -f2)" == "0" ]] && hy_st="${red}OFF${plain}"
            [[ "$(grep '^TC=' /etc/hammer-sb/protocols.conf | cut -d= -f2)" == "0" ]] && tc_st="${red}OFF${plain}"
            [[ "$(grep '^AN=' /etc/hammer-sb/protocols.conf | cut -d= -f2)" == "0" ]] && an_st="${red}OFF${plain}"
        fi
        echo -e "  Vless-Reality: ${vl_st}  端口:${yellow}${p_vl:-N/A}${plain}"
        echo -e "  Vmess-WS:      ${vm_st}  端口:${yellow}${p_vm:-N/A}${plain}"
        echo -e "  Hysteria2:     ${hy_st}  端口:${yellow}${p_hy:-N/A}${plain}"
        echo -e "  Tuic v5:       ${tc_st}  端口:${yellow}${p_tc:-N/A}${plain}"
        echo -e "  AnyTLS:        ${an_st}  端口:${yellow}${p_an:-N/A}${plain}"
        # WARP 状态
        local warp_domains=""
        [[ -f "/etc/hammer-sb/warp_domains.conf" ]] && warp_domains=$(cat /etc/hammer-sb/warp_domains.conf | tr -d '\n')
        local has_warp=$(jq -r '[.endpoints[]? | select(.type=="wireguard")] | length' "$sb_conf" 2>/dev/null || echo 0)
        if [[ "$has_warp" -gt 0 ]]; then
            local warp_split_st="${green}ON${plain}"
            [[ -z "$warp_domains" ]] && warp_split_st="${red}OFF${plain}"
            local warp_exit_ip=""
            local warp_country=""
            if systemctl is-active --quiet hammer-sb 2>/dev/null; then
                local mixed_port=$(grep '^MIXED=' /etc/hammer-sb/ports.conf 2>/dev/null | cut -d= -f2)
                # 如果没有 mixed 代理，自动添加
                if [[ -z "$mixed_port" ]]; then
                    mixed_port=$(shuf -i 20000-30000 -n 1)
                    jq --arg port "$mixed_port" \
                       '.inbounds += [{type:"mixed",tag:"in-mixed",listen:"127.0.0.1",listen_port:($port|tonumber)}]' \
                       "$sb_conf" > "${sb_conf}.tmp" && mv "${sb_conf}.tmp" "$sb_conf"
                    echo "MIXED=$mixed_port" >> /etc/hammer-sb/ports.conf
                    systemctl reload hammer-sb 2>/dev/null
                    sleep 1
                fi
                local trace_res=$(curl -s4m4 -x http://127.0.0.1:$mixed_port https://cloudflare-dns.com/cdn-cgi/trace 2>/dev/null)
                warp_exit_ip=$(echo "$trace_res" | grep -oP 'ip=\K[0-9.]+')
                warp_country=$(echo "$trace_res" | grep -oP 'loc=\K[A-Z]+')
            fi
            local warp_ip_info=""
            if [[ -n "$warp_exit_ip" ]]; then
                warp_ip_info="  出口IP:${green}${warp_exit_ip}${plain}"
                [[ -n "$warp_country" ]] && warp_ip_info="${warp_ip_info} (${yellow}${warp_country}${plain})"
            fi
            echo -e "  WARP分流:      ${warp_split_st}  域名:${yellow}${warp_domains:-全部走WARP}${plain}"
            echo -e "  WARP分流状态:  ${green}已启用${plain}${warp_ip_info}"
        else
            echo -e "  WARP:          ${red}未创建${plain}"
        fi
    fi
    local sub_db="/etc/hammer-sb/subscriptions.json"
    if [[ -s "$sub_db" ]]; then
        local sub_total=$(jq 'length' "$sub_db" 2>/dev/null || echo 0)
        local sub_active=$(jq '[.[] | select(.active_runtime == true)] | length' "$sub_db" 2>/dev/null || echo 0)
        local sub_inactive=$((sub_total - sub_active))
        local sub_used=$(jq -r '([.[].used_bytes // 0] | add // 0) / 1073741824 | . * 100 | floor / 100' "$sub_db" 2>/dev/null || echo 0)
        echo -e "独立订阅: ${yellow}${sub_total}${plain}个  生效:${green}${sub_active}${plain}  停用/到期/超额:${red}${sub_inactive}${plain}  合计已用:${yellow}${sub_used} GB${plain}"
    else
        echo -e "独立订阅: ${yellow}尚未创建${plain}"
    fi
}

# ==================== 主菜单 ====================
show_menu() {
    clear
    echo -e "${blue}====================================================================================${plain}"
    echo -e "         ${blue}大锤sand-box 终极运维看板${plain}    快捷: ${yellow}sb${plain}/${yellow}dc${plain}"
    echo -e "${blue}====================================================================================${plain}"
    show_status
    echo -e "${blue}~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~${plain}"
    echo -e "${yellow} 1.${plain} 安装/更新 Sing-box              ${yellow} 2.${plain} 卸载 Sing-box"
    echo -e " ----------------------------------------------------------------------------------"
    echo -e "${yellow} 3.${plain} 变更配置 【端口/UUID/证书/地址映射】"
    echo -e "${yellow} 4.${plain} 协议管理 【开关/重启服务】"
    echo -e "${yellow} 5.${plain} WARP 管理 【分流/直连/出口IP】"
    echo -e " ----------------------------------------------------------------------------------"
    echo -e "${yellow} 6.${plain} 独立订阅 【用户/流量/到期/撤销】"
    echo -e "${yellow} 7.${plain} 系统优化 【BBR/内核版本/日志】"
    echo -e "${yellow} 8.${plain} VPS 体检 【回程/IP质量/跑分】"
    echo -e " ----------------------------------------------------------------------------------"
    echo -e "${yellow} 0.${plain} 退出"
    echo -e "${blue}====================================================================================${plain}"
}

# ==================== 子菜单3: 变更配置 ====================
menu_config() {
    while true; do
        clear
        echo -e "${blue}==================== 变更配置 ====================${plain}"
        echo -e "${yellow} 1.${plain} 更改五协议端口"
        echo -e "${yellow} 2.${plain} 更换全协议 UUID (密码)"
        echo -e "${yellow} 3.${plain} 更换 Vmess-WS 路径"
        echo -e "${yellow} 4.${plain} 更换 Reality 伪装域名"
        echo -e "${yellow} 5.${plain} 重新生成自签证书"
        echo -e "${yellow} 6.${plain} 设置地址映射 (NAT/VM)"
        echo -e "${yellow} 0.${plain} 返回上层"
        read -p "请选择: " c
        case $c in
            1) # 更改五协议端口
               local config="/etc/hammer-sb/config.json"
               if [[ ! -f "$config" ]]; then
                   log_error "请先初始化配置。"; read -p "按回车继续..."; continue
               fi
               echo -e "当前端口:"
               source /etc/hammer-sb/ports.conf 2>/dev/null
               echo -e "  VL:${yellow}${VL}${plain}  VM:${yellow}${VM}${plain}  HY:${yellow}${HY}${plain}  TC:${yellow}${TC}${plain}  AN:${yellow}${AN}${plain}"
               echo -e "输入新端口 (留空保持不变):"
               read -p "Vless-Reality 端口: " new_vl
               read -p "Vmess-WS 端口: " new_vm
               read -p "Hysteria2 端口: " new_hy
               read -p "Tuic v5 端口: " new_tc
               read -p "AnyTLS 端口: " new_an
               # 更新 config.json 中的端口
               [[ -n "$new_vl" ]] && jq --arg p "$new_vl" '(.inbounds[] | select(.tag=="in-vl")).listen_port = ($p|tonumber)' "$config" > "${config}.tmp" && mv "${config}.tmp" "$config" && sed -i "s/^VL=.*/VL=$new_vl/" /etc/hammer-sb/ports.conf
               [[ -n "$new_vm" ]] && jq --arg p "$new_vm" '(.inbounds[] | select(.tag=="in-vm")).listen_port = ($p|tonumber)' "$config" > "${config}.tmp" && mv "${config}.tmp" "$config" && sed -i "s/^VM=.*/VM=$new_vm/" /etc/hammer-sb/ports.conf
               [[ -n "$new_hy" ]] && jq --arg p "$new_hy" '(.inbounds[] | select(.tag=="in-hy")).listen_port = ($p|tonumber)' "$config" > "${config}.tmp" && mv "${config}.tmp" "$config" && sed -i "s/^HY=.*/HY=$new_hy/" /etc/hammer-sb/ports.conf
               [[ -n "$new_tc" ]] && jq --arg p "$new_tc" '(.inbounds[] | select(.tag=="in-tc")).listen_port = ($p|tonumber)' "$config" > "${config}.tmp" && mv "${config}.tmp" "$config" && sed -i "s/^TC=.*/TC=$new_tc/" /etc/hammer-sb/ports.conf
               [[ -n "$new_an" ]] && jq --arg p "$new_an" '(.inbounds[] | select(.tag=="in-an")).listen_port = ($p|tonumber)' "$config" > "${config}.tmp" && mv "${config}.tmp" "$config" && sed -i "s/^AN=.*/AN=$new_an/" /etc/hammer-sb/ports.conf
               systemctl reload hammer-sb 2>/dev/null || systemctl start hammer-sb
               # 开了端口跳跃的话，REDIRECT 目标端口要跟着新 HY 端口刷新
               if grep -q '^HY_HOP=' /etc/hammer-sb/ports.conf 2>/dev/null; then apply_port_hop_now; fi
               log_info "端口已更新并重载。"
               read -p "按回车继续..." ;;
            2) # 更换 UUID
               local config="/etc/hammer-sb/config.json"
               if [[ ! -f "$config" ]]; then
                   log_error "请先初始化配置。"; read -p "按回车继续..."; continue
               fi
               local old_uuid=$(jq -r '.inbounds[0].users[0].uuid' "$config")
               echo -e "当前UUID: ${yellow}${old_uuid}${plain}"
               read -p "输入新UUID (回车随机生成): " new_uuid
               [[ -z "$new_uuid" ]] && new_uuid=$(cat /proc/sys/kernel/random/uuid)
               # 更新所有协议的 UUID
               jq --arg uuid "$new_uuid" '(.inbounds[] | .users[]?).uuid = $uuid | (.inbounds[] | .users[]?).password = $uuid | (.inbounds[] | select(.type=="anytls") | .users[]?).password = $uuid' "$config" > "${config}.tmp" && mv "${config}.tmp" "$config"
               systemctl reload hammer-sb 2>/dev/null || systemctl start hammer-sb
               log_info "UUID 已更换为: $new_uuid"
               read -p "按回车继续..." ;;
            3) # 更换 Vmess 路径
               local config="/etc/hammer-sb/config.json"
               local old_path=$(jq -r '.inbounds[] | select(.tag=="in-vm") | .transport.path // "/hammer-vm"' "$config")
               echo -e "当前Vmess路径: ${yellow}${old_path}${plain}"
               read -p "输入新路径 (如 /new-path): " new_path
               if [[ -n "$new_path" ]]; then
                   jq --arg p "$new_path" '(.inbounds[] | select(.tag=="in-vm")).transport.path = $p' "$config" > "${config}.tmp" && mv "${config}.tmp" "$config"
                   systemctl reload hammer-sb 2>/dev/null || systemctl start hammer-sb
                   log_info "Vmess 路径已更换为: $new_path"
               fi
               read -p "按回车继续..." ;;
            4) # 更换 Reality 伪装域名
               local config="/etc/hammer-sb/config.json"
               local old_sni=$(jq -r '.inbounds[] | select(.tag=="in-vl") | .tls.server_name // "apple.com"' "$config")
               echo -e "当前伪装域名: ${yellow}${old_sni}${plain}"
               read -p "输入新伪装域名 (如 www.microsoft.com): " new_sni
               if [[ -n "$new_sni" ]]; then
                   jq --arg sni "$new_sni" --argjson port 443 \
                      '(.inbounds[] | select(.tag=="in-vl")).tls.server_name = $sni | (.inbounds[] | select(.tag=="in-vl")).tls.reality.handshake.server = $sni | (.inbounds[] | select(.tag=="in-vl")).tls.reality.handshake.server_port = $port' \
                      "$config" > "${config}.tmp" && mv "${config}.tmp" "$config"
                   systemctl reload hammer-sb 2>/dev/null || systemctl start hammer-sb
                   log_info "伪装域名已更换为: $new_sni"
               fi
               read -p "按回车继续..." ;;
            5) # 重新生成自签证书
               openssl req -x509 -nodes -newkey ec:<(openssl ecparam -name prime256v1) -keyout /etc/hammer-sb/key.pem -out /etc/hammer-sb/cert.pem -days 3650 -subj "/CN=www.bing.com" >/dev/null 2>&1
               systemctl reload hammer-sb 2>/dev/null
               log_info "自签证书已重新生成。"
               read -p "按回车继续..." ;;
            6) set_addr_map; read -p "按回车继续..." ;;
            0) return ;;
        esac
    done
}

# ==================== 子菜单4: 协议管理 ====================
menu_proto() {
    while true; do
        clear
        echo -e "${blue}==================== 协议管理 ====================${plain}"
        echo -e "${yellow} 1.${plain} 协议开关管理"
        echo -e "${yellow} 2.${plain} 五协议初始化 (重置配置)"
        echo -e "${yellow} 3.${plain} 启动/重启 Sing-box"
        echo -e "${yellow} 4.${plain} 停止 Sing-box"
        echo -e "${yellow} 0.${plain} 返回上层"
        read -p "请选择: " c
        case $c in
            1) manage_protocols ;;
            2) generate_config; read -p "按回车继续..." ;;
            3) systemctl restart hammer-sb 2>/dev/null || systemctl start hammer-sb
               log_info "Sing-box 已重启。"
               read -p "按回车继续..." ;;
            4) systemctl stop hammer-sb 2>/dev/null
               log_info "Sing-box 已停止。"
               read -p "按回车继续..." ;;
            0) return ;;
        esac
    done
}

# ==================== 子菜单5: WARP 管理 ====================
menu_warp() {
    while true; do
        clear
        echo -e "${blue}==================== WARP 分流管理 ====================${plain}"
        local sb_conf="/etc/hammer-sb/config.json"
        local has_warp=0
        [[ -f "$sb_conf" ]] && has_warp=$(jq -r '[.endpoints[]? | select(.type=="wireguard")] | length' "$sb_conf" 2>/dev/null || echo 0)
        local warp_domains=""
        [[ -f "/etc/hammer-sb/warp_domains.conf" ]] && warp_domains=$(cat /etc/hammer-sb/warp_domains.conf | tr -d '\n')
        if [[ "$has_warp" -gt 0 ]]; then
            local warp_split_st="${green}已开启${plain}"
            [[ -z "$warp_domains" ]] && warp_split_st="${yellow}全局全部走WARP${plain}"
            echo -e "WARP状态:   ${green}已启用 (单路分流)${plain}"
            echo -e "分流域名:   ${yellow}${warp_domains:-全部走WARP}${plain}"
        else
            echo -e "WARP状态:   ${red}未开启${plain}"
        fi
        echo -e "${blue}--------------------------------------------------${plain}"
        echo -e "${yellow} 1.${plain} 配置分流域名 (指定域名走WARP，其余直连)"
        echo -e "${yellow} 2.${plain} 重新安装/开启 WARP"
        echo -e "${yellow} 3.${plain} 手动更换 WARP 出口 IP"
        echo -e "${yellow} 4.${plain} 检测当前 WARP 出口连通性与 IP 状态"
        echo -e "${yellow} 5.${plain} 设置定时自动更换 WARP IP (防风控拉黑)"
        echo -e "${yellow} 6.${plain} 彻底关闭/移除 WARP (恢复纯 VPS 原生直连)"
        echo -e "${yellow} 0.${plain} 返回上层"
        read -p "请选择: " c
        case $c in
            1) # 分流配置二级菜单
               menu_warp_domains ;;
            2) # 重新开通/安装单路 WARP
               update_config_with_warp
               read -p "按回车继续..." ;;
            3) # 更换 IP
               bash /root/hammer-sandbox/warp_rotate.sh 2>/dev/null || bash ./warp_rotate.sh
               read -p "按回车继续..." ;;
            4) # 检测状态
               check_warp_health
               read -p "按回车继续..." ;;
            5) # 定时自动轮换
               menu_warp_cron ;;
            6) # 彻底关闭 WARP
               disable_warp
               read -p "按回车继续..." ;;
            0) return ;;
        esac
    done
}

# ==================== WARP 智能巡检与自动容灾更换 ====================
menu_warp_cron() {
    local cron_cmd="/bin/bash /root/hammer-sandbox/warp_watchdog.sh >/dev/null 2>&1"
    while true; do
        clear
        echo -e "${blue}==================== WARP 智能巡检与故障自动更换 ====================${plain}"
        local cur_cron=$(crontab -l 2>/dev/null | grep -E "warp_watchdog\.sh|warp_rotate\.sh")
        if [[ -n "$cur_cron" ]]; then
            echo -e "当前巡检状态: ${green}已开启${plain}"
            echo -e "调度规则:     ${yellow}${cur_cron}${plain}"
        else
            echo -e "当前巡检状态: ${red}未开启${plain}"
        fi
        echo -e "工作机制:     ${cyan}定时探测 Gemini/Google 连通与风控状态，正常时不切 IP；仅当被拦截时自动换新 IP${plain}"
        echo -e "${blue}------------------------------------------------------------${plain}"
        echo -e "${yellow} 1.${plain} 每 1 小时智能巡检一次 (推荐，及时发现拦截并自愈)"
        echo -e "${yellow} 2.${plain} 每 2 小时智能巡检一次"
        echo -e "${yellow} 3.${plain} 每 30 分钟智能巡检一次 (高灵敏容灾)"
        echo -e "${yellow} 4.${plain} 自定义巡检间隔 (小时)"
        echo -e "${yellow} 5.${plain} 查看最近巡检与更换日志"
        echo -e "${yellow} 6.${plain} 关闭定时智能巡检"
        echo -e "${yellow} 0.${plain} 返回上层"
        echo -e "${blue}------------------------------------------------------------${plain}"
        read -p "请选择: " opt
        case $opt in
            1)
                (crontab -l 2>/dev/null | grep -vE "warp_watchdog\.sh|warp_rotate\.sh"; echo "0 * * * * $cron_cmd") | crontab -
                log_info "已成功设置：每 1 小时智能巡检并自动容灾！"
                read -p "按回车继续..." ;;
            2)
                (crontab -l 2>/dev/null | grep -vE "warp_watchdog\.sh|warp_rotate\.sh"; echo "0 */2 * * * $cron_cmd") | crontab -
                log_info "已成功设置：每 2 小时智能巡检并自动容灾！"
                read -p "按回车继续..." ;;
            3)
                (crontab -l 2>/dev/null | grep -vE "warp_watchdog\.sh|warp_rotate\.sh"; echo "*/30 * * * * $cron_cmd") | crontab -
                log_info "已成功设置：每 30 分钟智能巡检并自动容灾！"
                read -p "按回车继续..." ;;
            4)
                read -p "请输入巡检间隔小时数 (1-23之间的整数): " hours
                if [[ "$hours" =~ ^[0-9]+$ ]] && [ "$hours" -ge 1 ] && [ "$hours" -le 23 ]; then
                    (crontab -l 2>/dev/null | grep -vE "warp_watchdog\.sh|warp_rotate\.sh"; echo "0 */$hours * * * $cron_cmd") | crontab -
                    log_info "已成功设置：每 $hours 小时智能巡检并自动容灾！"
                else
                    log_error "输入无效，必须是 1 到 23 的整数！"
                fi
                read -p "按回车继续..." ;;
            5)
                echo -e "${yellow}--- 最近巡检记录 (/var/log/hammer-warp-watchdog.log) ---${plain}"
                if [[ -f /var/log/hammer-warp-watchdog.log ]]; then
                    tail -n 25 /var/log/hammer-warp-watchdog.log
                else
                    echo "暂无巡检日志，任务触发后将自动生成。"
                fi
                echo -e "${yellow}-------------------------------------------------------${plain}"
                read -p "按回车继续..." ;;
            6)
                (crontab -l 2>/dev/null | grep -vE "warp_watchdog\.sh|warp_rotate\.sh") | crontab -
                log_info "已成功取消定时智能巡检任务。"
                read -p "按回车继续..." ;;
            0)
                return ;;
        esac
    done
}

# WARP 规则热更新辅助函数
apply_warp_domains() {
    local domains="$1"
    echo "$domains" > /etc/hammer-sb/warp_domains.conf
    local config="/etc/hammer-sb/config.json"
    if [[ -f "$config" ]]; then
        jq '.route.rules = ([{action:"sniff"}] + [.route.rules[]? | select(((.outbound? // "") != "Warp-Pool") and (.action? != "sniff") and ((.protocol? // "") != "dns"))])' "$config" > "${config}.tmp" && mv "${config}.tmp" "$config"
        if [[ -n "$domains" ]]; then
            local domain_json=$(echo "$domains,cloudflare-dns.com" | tr ',' '\n' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//' | sed '/^$/d' | sort -u | jq -R . | jq -sc .)
            jq --argjson domains "$domain_json" \
               '.route.rules += [{domain_suffix:$domains,outbound:"Warp-Pool"}]' \
               "$config" > "${config}.tmp" && mv "${config}.tmp" "$config"
        else
            jq '.route.rules += [{inbound:["in-vl","in-vm","in-hy","in-tc","in-an","in-mixed"],outbound:"Warp-Pool"}]' \
               "$config" > "${config}.tmp" && mv "${config}.tmp" "$config"
        fi
        cp "$config" /etc/hammer-sb/base_config.json
        systemctl reload hammer-sb 2>/dev/null || systemctl start hammer-sb
        log_info "分流规则已更新并热重载生效！"
    fi
}

# ==================== WARP 域名分流二级菜单 ====================
menu_warp_domains() {
    # 常用预设模板
    local pkg_ai="openai.com,chatgpt.com,oaistatic.com,oaiusercontent.com,google.com,googleapis.com,googleusercontent.com,gstatic.com,gemini.google.com,proactivebackend-pa.googleapis.com,alkalimakersuite-pa.clients6.google.com,anthropic.com,claude.ai"
    local pkg_media="netflix.com,netflix.net,nflximg.net,nflxvideo.net,nflxso.net,nflxext.com,disneyplus.com,disney-portal.my.onetrust.com,dssott.com,spotify.com,tiktok.com,byteoversea.com,ibytedtos.com"
    local pkg_rec="${pkg_ai},${pkg_media}"

    while true; do
        clear
        local current_domains=""
        [[ -f "/etc/hammer-sb/warp_domains.conf" ]] && current_domains=$(cat /etc/hammer-sb/warp_domains.conf | tr -d '\n')
        echo -e "${blue}==================== WARP 域名分流策略 ====================${plain}"
        echo -e "当前分流规则: ${yellow}${current_domains:-全部流量走 WARP}${plain}"
        echo -e "${blue}------------------------------------------------------------${plain}"
        echo -e "${yellow} 1.${plain} 一键应用【标准全能预设】(OpenAI+Gemini+Claude+Netflix+Disney+Spotify)"
        echo -e "${yellow} 2.${plain} 一键应用【AI 专属预设】(OpenAI/ChatGPT + Google/Gemini + Claude)"
        echo -e "${yellow} 3.${plain} 一键应用【流媒体预设】(Netflix + Disney+ + Spotify + TikTok)"
        echo -e "${yellow} 4.${plain} 手动追加自定义域名 (在当前规则后增加)"
        echo -e "${yellow} 5.${plain} 手动完全重写分流域名"
        echo -e "${yellow} 6.${plain} 清空分流规则 (全部流量走 WARP)"
        echo -e "${yellow} 0.${plain} 返回上层"
        echo -e "${blue}------------------------------------------------------------${plain}"
        read -p "请选择: " opt
        case $opt in
            1)
                apply_warp_domains "$pkg_rec"
                read -p "已成功应用标准全能预设，按回车继续..." ;;
            2)
                apply_warp_domains "$pkg_ai"
                read -p "已成功应用 AI 专属预设，按回车继续..." ;;
            3)
                apply_warp_domains "$pkg_media"
                read -p "已成功应用流媒体预设，按回车继续..." ;;
            4)
                echo -e "当前分流域名: ${yellow}${current_domains}${plain}"
                read -p "请输入要追加的域名 (多个用逗号隔开): " add_domains
                if [[ -n "$add_domains" ]]; then
                    local merged=""
                    if [[ -n "$current_domains" ]]; then
                        merged="${current_domains},${add_domains}"
                    else
                        merged="${add_domains}"
                    fi
                    apply_warp_domains "$merged"
                    read -p "已成功追加分流域名，按回车继续..."
                fi ;;
            5)
                echo -e "当前分流域名: ${yellow}${current_domains}${plain}"
                read -p "请输入完整分流域名 (多个逗号隔开, 留空则全部走WARP): " new_all
                apply_warp_domains "$new_all"
                read -p "分流规则已更新，按回车继续..." ;;
            6)
                apply_warp_domains ""
                read -p "已设置为全局流量走 WARP，按回车继续..." ;;
            0)
                return ;;
        esac
    done
}

# ==================== 子菜单6: 订阅推送 ====================
menu_sub() {
    while true; do
        clear
        echo -e "${blue}==================== 订阅推送 ====================${plain}"
        echo -e "${blue}--------------------------------------------------${plain}"
        echo -e "${yellow} 1.${plain} 管理独立 Token 订阅"
        echo -e "${yellow} 0.${plain} 返回上层"
        read -p "请选择: " c
        case $c in
            1) manage_subscriptions ;;
            0) return ;;
        esac
    done
}

# ==================== 子菜单7: 系统优化 ====================
menu_system() {
    while true; do
        clear
        echo -e "${blue}==================== 系统优化 ====================${plain}"
        echo -e "${yellow} 1.${plain} 开启/重置 TCP BBR 加速"
        echo -e "${yellow} 2.${plain} 更新/切换 Sing-box 内核版本"
        echo -e "${yellow} 3.${plain} 查看 Sing-box 运行日志"
        echo -e "${yellow} 4.${plain} 启动/重启只读订阅服务"
        echo -e "${yellow} 5.${plain} 开启/重置 TCP MSS 钳制 (1240)"
        echo -e "${yellow} 6.${plain} 开启/重置 Hysteria2 端口跳跃 (UDP 20000-30000)"
        echo -e "${yellow} 0.${plain} 返回上层"
        read -p "请选择: " c
        case $c in
            1) enable_bbr; read -p "按回车继续..." ;;
            2) install_kernel; setup_service; read -p "按回车继续..." ;;
            3) journalctl -u hammer-sb -f -n 20 ;;
            4) install_subscription_service; read -p "按回车继续..." ;;
            5) enable_mss_clamp; read -p "按回车继续..." ;;
            6) enable_port_hop; read -p "按回车继续..." ;;
            0) return ;;
        esac
    done
}

# ==================== 子菜单8: VPS 体检 ====================
menu_bench() {
    while true; do
        show_bench_menu
        read -p "请输入编号 (0返回): " bchoice
        [[ "$bchoice" == "0" ]] && break
        run_bench "$bchoice"
    done
}

# ==================== 主循环 ====================
main() {
    if systemctl is-enabled --quiet hammer-sub 2>/dev/null; then
        local sub_upgrade_log
        if ! sub_upgrade_log=$(install_subscription_service 2>&1); then
            log_warn "订阅服务升级同步失败，原因如下："
            echo "$sub_upgrade_log" | tail -n 12
        fi
    fi
    update_stats
    while true; do
        show_menu
        read -p "请输入对应的操作编号: " choice
        case $choice in
            1) install_base_deps; install_kernel; setup_service; read -p "完成，按回车键继续..." ;;
            2) uninstall_sb; read -p "完成，按回车键继续..." ;;
            3) menu_config ;;
            4) menu_proto ;;
            5) menu_warp ;;
            6) menu_sub ;;
            7) menu_system ;;
            8) menu_bench ;;
            0) exit 0 ;;
            *) sleep 1 ;;
        esac
    done
}

main
