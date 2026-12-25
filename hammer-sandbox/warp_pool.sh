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
        -H "User-Agent: okhttp/3.12.1" \
        -H "CF-Client-Version: a-6.10-2158" \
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

# ==================== WARP 接入点优选 (参考 BPB-Warp-Scanner / bepass-org/warp-plus / yonggekkk/warp-yg) ====================
# Cloudflare WARP 的免费出口 IP 是共享的，固定使用 engage.cloudflareclient.com:2408 时
# 既可能遇到握手失败，也会长期落在同一个被风控的出口 IP 上。
# 这里参考高星开源项目的做法：从 Cloudflare WARP 网段/端口里采样接入点，真实握手测试后
# 再检测出口 IP 与 Gemini 状态，选出可用且未被封的接入点；轮换时优先换到不同的出口 IP。
WARP_ENDPOINT_PREFIXES=(
    "162.159.192." "162.159.193." "162.159.195."
    "188.114.96." "188.114.97." "188.114.98." "188.114.99."
    "8.34.146." "8.39.214." "8.39.204." "8.6.112." "8.35.211." "8.39.125." "8.47.69."
)
WARP_ENDPOINT_PORTS=(2408 500 4500 1701)
WARP_UA="Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/128.0.0.0 Safari/537.36"

build_warp_candidates() {
    local -a list=(
        "162.159.192.1:2408" "162.159.193.1:2408" "162.159.195.1:2408"
        "162.159.192.7:2408" "162.159.192.1:500" "162.159.192.1:4500"
        "188.114.96.1:2408" "188.114.97.1:2408" "188.114.98.1:2408" "188.114.99.1:2408"
        "8.34.146.1:2408" "8.39.214.1:2408" "8.39.125.1:2408" "8.6.112.1:2408"
    )
    local i prefix last port
    for i in $(seq 1 10); do
        prefix=${WARP_ENDPOINT_PREFIXES[$((RANDOM % ${#WARP_ENDPOINT_PREFIXES[@]}))]}
        last=$((RANDOM % 254 + 1))
        port=${WARP_ENDPOINT_PORTS[$((RANDOM % ${#WARP_ENDPOINT_PORTS[@]}))]}
        list+=("${prefix}${last}:${port}")
    done
    printf '%s\n' "${list[@]}" | awk '!seen[$0]++' | shuf
}

# 通过指定本地 mixed 端口访问 Gemini，返回 OK / BLOCKED / REGION / TIMEOUT
gemini_status_via_proxy() {
    local port="$1"
    local resp
    resp=$(curl -s4 -m 8 -x "http://127.0.0.1:${port}" -A "$WARP_UA" -i "https://gemini.google.com/app" 2>&1)
    if echo "$resp" | grep -qi "google.com/sorry"; then
        echo "BLOCKED"
    elif echo "$resp" | grep -qiE "not supported in your country|unsupported_country"; then
        echo "REGION"
    elif echo "$resp" | grep -qi "HTTP/"; then
        echo "OK"
    else
        echo "TIMEOUT"
    fi
}

# 用临时 sing-box 实例探测单个 WARP 接入点
# 输出: OK|出口IP|地区|Gemini状态  或  FAIL|原因
probe_warp_endpoint() {
    local priv="$1" ip6="$2" res="$3" ep="$4" check_target="${5:-1}"
    local ep_ip="${ep%:*}" ep_port="${ep##*:}"
    local p cfg pid trace ip loc warp gstat
    local sb_bin="${SB_BINARY_PATH:-/usr/local/bin/sing-box}"
    p=$(shuf -i 23000-23999 -n 1)
    cfg=$(mktemp /tmp/hammer-warp-probe.XXXXXX.json)
    cat > "$cfg" <<EOF
{
  "log":{"level":"error"},
  "inbounds":[{"type":"mixed","tag":"in","listen":"127.0.0.1","listen_port":${p}}],
  "outbounds":[{"type":"direct","tag":"direct"}],
  "endpoints":[
    {
      "type":"wireguard",
      "tag":"warp",
      "address":["172.16.0.2/32","${ip6}/128"],
      "private_key":"${priv}",
      "peers":[{
        "address":"${ep_ip}",
        "port":${ep_port},
        "public_key":"bmXOC+F1FxEMF9dyiK2H5/1SUtzH0JuVo51h2wPfgyo=",
        "reserved":${res},
        "allowed_ips":["0.0.0.0/0","::/0"],
        "persistent_keepalive_interval":25
      }],
      "mtu":1280
    }
  ],
  "route":{"rules":[{"inbound":["in"],"outbound":"warp"}],"final":"warp"}
}
EOF
    "$sb_bin" run -c "$cfg" >/dev/null 2>&1 &
    pid=$!
    sleep 0.5
    trace=""
    local attempt
    for attempt in 1 2; do
        trace=$(curl -s4 -m 4 -x "http://127.0.0.1:${p}" https://cloudflare-dns.com/cdn-cgi/trace 2>/dev/null)
        echo "$trace" | grep -q 'warp=on' && break
        sleep 0.4
    done
    ip=$(echo "$trace" | grep -oP '^ip=\K[0-9a-fA-F:.]+' | head -1)
    loc=$(echo "$trace" | grep -oP '^loc=\K[A-Z]+' | head -1)
    warp=$(echo "$trace" | grep -oP '^warp=\K[a-z]+' | head -1)
    if [[ "$warp" != "on" || -z "$ip" ]]; then
        kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null; rm -f "$cfg"
        echo "FAIL|${warp:-timeout}"
        return 1
    fi
    gstat="SKIP"
    if [[ "$check_target" == "1" ]]; then
        gstat=$(gemini_status_via_proxy "$p")
    fi
    kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null; rm -f "$cfg"
    echo "OK|${ip}|${loc:-?}|${gstat}"
}

# 在当前凭据下优选接入点。优先返回"Gemini 正常且出口 IP 不同于 old_ip"的接入点；
# 其次返回 Gemini 正常的接入点；仅在首次启用（old_ip 为空）时才允许回退到未验证健康的接入点。
select_warp_endpoint_for_account() {
    local priv="$1" ip6="$2" res="$3" old_ip="${4:-}" require_healthy="${5:-1}"
    local ep out status ip loc gstat
    local healthy_ep="" healthy_ip="" healthy_loc="" healthy_status=""
    local any_ep="" any_ip="" any_loc="" any_status=""
    local count=0
    while IFS= read -r ep; do
        [[ -z "$ep" ]] && continue
        count=$((count + 1))
        [[ "$count" -gt 26 ]] && break
        out=$(probe_warp_endpoint "$priv" "$ip6" "$res" "$ep" "$require_healthy")
        IFS='|' read -r status ip loc gstat <<< "$out"
        [[ "$status" == "OK" ]] || continue
        if [[ "$require_healthy" == "1" && "$gstat" != "OK" ]]; then
            [[ -z "$any_ep" ]] && { any_ep="$ep"; any_ip="$ip"; any_loc="$loc"; any_status="$gstat"; }
            continue
        fi
        if [[ -n "$old_ip" && "$ip" == "$old_ip" ]]; then
            [[ -z "$healthy_ep" ]] && { healthy_ep="$ep"; healthy_ip="$ip"; healthy_loc="$loc"; healthy_status="$gstat"; }
            continue
        fi
        echo "${ep}|${ip}|${loc}|${gstat}"
        return 0
    done < <(build_warp_candidates)

    if [[ -n "$healthy_ep" ]]; then
        echo "${healthy_ep}|${healthy_ip}|${healthy_loc}|${healthy_status}"
        return 0
    fi
    if [[ -z "$old_ip" && -n "$any_ep" ]]; then
        echo "${any_ep}|${any_ip}|${any_loc}|${any_status}"
        return 0
    fi
    return 1
}

# 将选定凭据 + 接入点写入 warp_pool.json (sing-box 1.13+ WireGuard Endpoint)
write_warp_pool_file() {
    local priv="$1" ip6="$2" res="$3" ep="$4"
    local peer_ip="${ep%:*}" peer_port="${ep##*:}"
    jq -n --arg priv "$priv" --arg ip6 "$ip6" --argjson res "$res" \
       --arg peer_ip "$peer_ip" --argjson peer_port "$peer_port" --arg tag "warp-pool-1" \
       '[{
          type:"wireguard",
          tag:$tag,
          address:["172.16.0.2/32",($ip6+"/128")],
          private_key:$priv,
          peers:[{
            address:$peer_ip,
            port:$peer_port,
            public_key:"bmXOC+F1FxEMF9dyiK2H5/1SUtzH0JuVo51h2wPfgyo=",
            reserved:$res,
            allowed_ips:["0.0.0.0/0","::/0"],
            persistent_keepalive_interval:25
          }],
          mtu:1280
        }]' > "${WARP_POOL_CONF}.tmp" && mv "${WARP_POOL_CONF}.tmp" "$WARP_POOL_CONF"
}

# 生成 WARP Endpoint (sing-box 1.13+ WireGuard Endpoint 格式)
# 参考社区优选方案：先注册凭据，再真实握手优选可用接入点；
# 首次启用时检测出口 IP 与 Gemini 可达性，避免直接落到拥塞/被風控的路径。
generate_warp_pool() {
    local pool_size=${1:-1}
    local attempt acc_info priv ip6 res chosen
    local ep exit_ip loc gstat
    log_info "正在向 Cloudflare 申请全新 WARP 凭据..."

    jq -n '[]' > "$WARP_POOL_CONF"

    chosen=""
    for attempt in 1 2; do
        acc_info=$(register_warp_account) || acc_info=""
        if [[ -z "$acc_info" ]]; then
            log_error "Cloudflare 凭据获取失败 (第 ${attempt} 次)"
            continue
        fi
        priv=$(echo "$acc_info" | cut -d'|' -f1)
        ip6=$(echo "$acc_info" | cut -d'|' -f2)
        res=$(echo "$acc_info" | cut -d'|' -f3)
        log_info "凭据申请成功，正在优选 WARP 接入点 (第 ${attempt} 次)..."
        chosen=$(select_warp_endpoint_for_account "$priv" "$ip6" "$res" "" "1")
        [[ -n "$chosen" ]] && break
        chosen=""
    done

    if [[ -z "$chosen" ]]; then
        log_error "未找到可用 WARP 接入点，请稍后重试。"
        return 1
    fi

    IFS='|' read -r ep exit_ip loc gstat <<< "$chosen"
    if ! write_warp_pool_file "$priv" "$ip6" "$res" "$ep"; then
        log_error "写入 WARP 配置失败。"
        return 1
    fi
    log_info "WARP 接入点注册成功: ${ep} | 出口 IP: ${exit_ip:-N/A} (${loc:-?}) | Gemini: ${gstat}"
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
    jq '.route.rules = [.route.rules[]? | select((.outbound? // "") != "Warp-Pool")]' \
       "$config" > "${config}.tmp" && mv "${config}.tmp" "$config"

    # 4. 确保混合端口与协议默认直连
    jq '.route.rules = [{action:"sniff"}] + [.route.rules[]? | select((.action? != "sniff") and ((.protocol? // "") != "dns"))]' \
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


