#!/bin/bash

# [大锤sand-box] WARP 池化管理模块 (WARP Pooling & Rotation) - Production Version
# 包含真正的 Cloudflare API 注册逻辑，兼容 sing-box 1.13+ (WireGuard Endpoint)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/core.sh" 2>/dev/null || source /root/hammer-sandbox/core.sh 2>/dev/null || source /etc/hammer-sb/core.sh 2>/dev/null

WARP_POOL_CONF="/etc/hammer-sb/warp_pool.json"

# 真正的 Cloudflare 账号注册函数 (Production API)
register_warp_account() {
    # 1. 生成客户端密钥对 (Generate Client Keypair)
    local kp=$($SB_BINARY_PATH generate wg-keypair 2>/dev/null || $SB_BINARY_PATH generate keypair 2>/dev/null)
    local priv_key=""
    local pub_key=""
    if echo "$kp" | jq -e . >/dev/null 2>&1; then
        priv_key=$(echo "$kp" | jq -r '.private_key // .privateKey // empty')
        pub_key=$(echo "$kp" | jq -r '.public_key // .publicKey // empty')
    fi
    if [[ -z "$priv_key" ]]; then
        priv_key=$(echo "$kp" | grep -i "private" | awk '{print $NF}' | tr -d '[:space:]')
    fi
    if [[ -z "$pub_key" ]]; then
        pub_key=$(echo "$kp" | grep -i "public" | awk '{print $NF}' | tr -d '[:space:]')
    fi

    # 2. 向 Cloudflare 注册
    local response=$(curl -s -X POST "https://api.cloudflareclient.com/v0a1922/reg" \
        -H "Content-Type: application/json" \
        -d "{\"key\":\"$pub_key\",\"install_id\":\"\",\"fcm_token\":\"\",\"referrer\":\"\",\"warp_enabled\":true,\"tos\":\"$(date +%FT%T%:z)\",\"type\":\"Android\",\"locale\":\"zh_CN\"}")

    # 3. 解析 ID 和 Token
    local id=$(echo "$response" | jq -r .id)
    local token=$(echo "$response" | jq -r .token)

    if [[ "$id" == "null" || -z "$id" ]]; then
        log_error "Cloudflare 注册失败，API 响应: $response" >&2
        return 1
    fi

    # 4. 获取正式配置并提取 Reserved 和 IPv6 地址
    local reg_detail=$(curl -s -H "Authorization: Bearer $token" \
        "https://api.cloudflareclient.com/v0a1922/reg/$id")

    # 提取客户端 IPv6 地址
    local ip6=$(echo "$reg_detail" | jq -r '.config.interface.addresses.v6 // "2606:4700:d0::1"')
    # 去除 CIDR 后缀 (/128)
    ip6=${ip6%%/*}

    # 提取 Reserved 字节 (client_id 转为 reserved 数组)
    local reserved_raw=$(echo "$reg_detail" | jq -r '.config.peers[0].reserved // empty')
    local res="[0,0,0]"
    if [[ -n "$reserved_raw" && "$reserved_raw" != "null" ]]; then
        res=$(echo "$reserved_raw" | jq -c .)
    else
        # 备用: 从 client_id 的 hex 编码提取 reserved 字节
        local client_id=$(echo "$reg_detail" | jq -r '.client_id // empty')
        if [[ -n "$client_id" && "$client_id" != "null" ]]; then
            local hex_id=$(echo -n "$client_id" | xxd -p | head -c 6)
            if [[ -n "$hex_id" ]]; then
                local b1=$((16#${hex_id:0:2}))
                local b2=$((16#${hex_id:2:2}))
                local b3=$((16#${hex_id:4:2}))
                res="[$b1,$b2,$b3]"
            fi
        fi
    fi

    echo "${priv_key}|${ip6}|${res}"
}

# 生成 WARP Endpoint (sing-box 1.13+ WireGuard Endpoint 格式)
# 内部单路 WARP 出口，专用于分流指定的网站/域名
generate_warp_pool() {
    local pool_size=${1:-1}
    log_info "正在向 Cloudflare 申请全新 WARP 凭据..."

    jq -n '[]' > "$WARP_POOL_CONF"

    acc_info=$(register_warp_account)
    if [[ $? -ne 0 || -z "$acc_info" ]]; then
        log_error "Cloudflare 凭据获取失败"
        return 1
    fi

    priv=$(echo "$acc_info" | cut -d'|' -f1)
    ip6=$(echo "$acc_info" | cut -d'|' -f2)
    res=$(echo "$acc_info" | cut -d'|' -f3)

    # 统一使用纯 WireGuard endpoint: warp-pool-1
    jq --arg priv "$priv" --arg ip6 "$ip6" --argjson res "$res" \
       --arg tag "warp-pool-1" \
       '. += [
         {
           type:"wireguard",
           tag:$tag,
           address:["172.16.0.2/32",($ip6+"/128")],
           private_key:$priv,
           peers:[{address:"engage.cloudflareclient.com",port:2408,public_key:"bmXOC+F1FxEMF9dyiK2H5/1SUtzH0JuVo51h2wPfgyo=",reserved:$res,allowed_ips:["0.0.0.0/0","::/0"]}],
           mtu:1280
         }
       ]' "$WARP_POOL_CONF" > "${WARP_POOL_CONF}.tmp" && mv "${WARP_POOL_CONF}.tmp" "$WARP_POOL_CONF"

    log_info "WARP 出口凭据注册成功。"
}

# 检测当前 WARP 出口 IP 与可用性
check_warp_health() {
    local mixed_port=$(grep '^MIXED=' /etc/hammer-sb/ports.conf 2>/dev/null | cut -d= -f2)
    local sb_conf="/etc/hammer-sb/config.json"
    if [[ -z "$mixed_port" || ! -f "$sb_conf" ]]; then
        echo -e "${red}错误: 未找到本地 mixed 代理或 sing-box 配置文件${plain}"
        return 1
    fi

    echo -e "${yellow}正在检测 WARP 出口连通性与 IP 状态...${plain}"
    local direct_ip=$(curl -s4m3 https://api.ipify.org 2>/dev/null)
    local trace_res=$(curl -s4m4 -x http://127.0.0.1:$mixed_port https://cloudflare-dns.com/cdn-cgi/trace 2>/dev/null)
    local warp_v4=$(echo "$trace_res" | grep -oP 'ip=\K[0-9.]+')
    local warp_loc=$(echo "$trace_res" | grep -oP 'loc=\K[A-Z]+')
    local warp_v6=$(jq -r '.[0].address[1] // empty' /etc/hammer-sb/warp_pool.json 2>/dev/null)
    echo -e "VPS原生出口IP:   ${green}${direct_ip:-检测超时}${plain}"
    echo -e "WARP出口IPv4:    ${green}${warp_v4:-检测超时}${plain} ${warp_loc:+[国家/地区: ${yellow}${warp_loc}${plain}]}"
    echo -e "WARP内部出口IPv6: ${yellow}${warp_v6:-未获取}${plain}"

    # 验证分流目标（例如 gemini.google.com）走 WARP 的连通性
    local trace_out=$(curl -s4m6 -x http://127.0.0.1:$mixed_port https://gemini.google.com/ -I 2>&1)
    if echo "$trace_out" | grep -qi "HTTP/"; then
        echo -e "分流目标连通性:   ${green}正常 (WARP 分流通道畅通)${plain}"
    else
        echo -e "分流目标连通性:   ${red}连接超时/失败 (WARP 网络可能受阻)${plain}"
    fi

    # Netflix 检测
    local nf=$(curl -s4m5 -x http://127.0.0.1:$mixed_port https://www.netflix.com/title/80018499 2>/dev/null | head -n1)
    if [[ -n "$nf" ]]; then
        echo -e "流媒体 Netflix:   ${green}已解锁${plain}"
    else
        echo -e "流媒体 Netflix:   ${yellow}未解锁/受限${plain}"
    fi
}

# 彻底关闭/移除 WARP，恢复 100% 纯原生 VPS 直连
disable_warp() {
    local config="/etc/hammer-sb/config.json"
    local base="/etc/hammer-sb/base_config.json"

    if [[ ! -f "$config" ]]; then
        log_error "未找到 sing-box 配置文件。"
        return 1
    fi

    log_info "正在关闭 WARP 并清理相关路由规则..."

    # 1. 清理 endpoints 中所有的 warp wireguard
    if jq -e '.endpoints' "$config" >/dev/null 2>&1; then
        jq '.endpoints = [.endpoints[] | select((.tag | startswith("warp-")) | not)]' \
           "$config" > "${config}.tmp" && mv "${config}.tmp" "$config"
    fi

    # 2. 清理 outbounds 中的 Warp-Pool (安全过滤数组)
    jq '.outbounds = [.outbounds[] | select((.tag == "Warp-Pool" or (.tag | startswith("warp-"))) | not)]' \
       "$config" > "${config}.tmp" && mv "${config}.tmp" "$config"

    # 3. 清理所有目标为 Warp-Pool 的 route rules，以及旧 domain 规则，以及可能残留的入站限制
    jq '.route.rules = [.route.rules[] | select(.outbound != "Warp-Pool" and (.domain? | not))]' \
       "$config" > "${config}.tmp" && mv "${config}.tmp" "$config"

    # 4. 确保混合端口与协议默认直连
    jq 'del(.route.rules[] | select(.inbound?))' \
       "$config" > "${config}.tmp" && mv "${config}.tmp" "$config"

    # 5. 清理本地缓存
    echo "[]" > /etc/hammer-sb/warp_pool.json
    rm -f /etc/hammer-sb/warp_domains.conf

    cp "$config" "$base"

    # 6. 校验并热重载
    if /usr/local/bin/sing-box check -c "$config" 2>/dev/null; then
        systemctl restart hammer-sb 2>/dev/null || systemctl start hammer-sb
        log_info "WARP 已成功彻底关闭！当前所有流量 100% 走 VPS 原生直连。"
    else
        log_error "配置校验失败，请检查。"
        /usr/local/bin/sing-box check -c "$config"
        return 1
    fi
}


