#!/bin/bash

# [大锤sand-box] 配置生成模块 (Final Expert Version)
# 5协议 + 域名分流，WARP 池由选项7单独管理

source ./core.sh

SB_CONFIG_DIR="/etc/hammer-sb"
BASE_CONF="$SB_CONFIG_DIR/base_config.json"
DOMAIN_CONF="$SB_CONFIG_DIR/warp_domains.conf"

# 参数初始化
uuid=$(cat /proc/sys/kernel/random/uuid)
fetch_ip() { export pub_ip=$(curl -s4m3 icanhazip.com || echo "您的IP"); }

# 生成密钥对 (复用)
gen_keys() {
    rkp=$($SB_BINARY_PATH generate reality-keypair 2>/dev/null)
    if echo "$rkp" | jq -e . >/dev/null 2>&1; then
        priv_key=$(echo "$rkp" | jq -r '.private_key // .privateKey // empty')
        pub_key=$(echo "$rkp" | jq -r '.public_key // .publicKey // empty')
    fi
    if [[ -z "$priv_key" ]]; then
        priv_key=$(echo "$rkp" | grep -i "private" | awk '{print $NF}')
    fi
    if [[ -z "$pub_key" ]]; then
        pub_key=$(echo "$rkp" | grep -i "public" | awk '{print $NF}')
    fi
    short_id=$(openssl rand -hex 8)
    # 持久化 public_key (config.json 里只有 private_key)
    echo "$pub_key" > "$SB_CONFIG_DIR/reality_pub.key"
    echo "$short_id" > "$SB_CONFIG_DIR/reality_sid.key"
}

generate_config() {
    log_info "正在启动大锤 [专家模式] 配置生成..."
    mkdir -p "$SB_CONFIG_DIR"

    gen_keys

    # 交互式端口设置 (回车随机，对标 yg)
    rm -f "$PORTS_CONF"
    echo -e "${blue}======================================${plain}"
    echo -e "${green}   端口设置 (回车跳过为随机端口)     ${plain}"
    echo -e "${blue}======================================${plain}"

    read -p "设置 Vless-Reality 端口 (回车随机): " input_p_vl
    if [[ -n "$input_p_vl" ]]; then
        p_vl="$input_p_vl"
    else
        chooseport; p_vl="$port"
    fi

    read -p "设置 Vmess-WS 端口 (回车随机): " input_p_vm
    if [[ -n "$input_p_vm" ]]; then
        p_vm="$input_p_vm"
    else
        chooseport; p_vm="$port"
    fi

    read -p "设置 Hysteria2 端口 (回车随机): " input_p_hy
    if [[ -n "$input_p_hy" ]]; then
        p_hy="$input_p_hy"
    else
        chooseport; p_hy="$port"
    fi

    read -p "设置 Tuic v5 端口 (回车随机): " input_p_tc
    if [[ -n "$input_p_tc" ]]; then
        p_tc="$input_p_tc"
    else
        chooseport; p_tc="$port"
    fi

    read -p "设置 AnyTLS 端口 (回车随机): " input_p_an
    if [[ -n "$input_p_an" ]]; then
        p_an="$input_p_an"
    else
        chooseport; p_an="$port"
    fi

    # 保存端口到 ports.conf
    cat > "$PORTS_CONF" <<EOF
VL=$p_vl
VM=$p_vm
HY=$p_hy
TC=$p_tc
AN=$p_an
EOF
    log_info "端口分配: VL=$p_vl VM=$p_vm HY=$p_hy TC=$p_tc AN=$p_an"

    # 用 jq 构建 JSON
    local tmp_inbounds="/tmp/hammer_inbounds.json"
    local tmp_outbounds="/tmp/hammer_outbounds.json"
    local tmp_rules="/tmp/hammer_rules.json"

    # --- 构建 inbounds: 5 协议 ---
    jq -n '[]' > "$tmp_inbounds"

    jq --arg port "$p_vl" --arg uuid "$uuid" --arg priv "$priv_key" --arg sid "$short_id" \
       '. += [{type:"vless",tag:"in-vl",listen:"::",listen_port:($port|tonumber),users:[{uuid:$uuid,flow:"xtls-rprx-vision"}],tls:{enabled:true,server_name:"apple.com",reality:{enabled:true,handshake:{server:"apple.com",server_port:443},private_key:$priv,short_id:[$sid]}}}]' \
       "$tmp_inbounds" > "${tmp_inbounds}.tmp" && mv "${tmp_inbounds}.tmp" "$tmp_inbounds"

    jq --arg port "$p_vm" --arg uuid "$uuid" \
       '. += [{type:"vmess",tag:"in-vm",listen:"::",listen_port:($port|tonumber),users:[{uuid:$uuid,alterId:0}],tls:{enabled:true,server_name:"www.bing.com",alpn:["http/1.1"],certificate_path:"/etc/hammer-sb/cert.pem",key_path:"/etc/hammer-sb/key.pem"},transport:{type:"ws",path:"/hammer-vm",early_data_header_name:"Sec-WebSocket-Protocol"}}]' \
       "$tmp_inbounds" > "${tmp_inbounds}.tmp" && mv "${tmp_inbounds}.tmp" "$tmp_inbounds"

    jq --arg port "$p_hy" --arg uuid "$uuid" \
       '. += [{type:"hysteria2",tag:"in-hy",listen:"::",listen_port:($port|tonumber),users:[{password:$uuid}],tls:{enabled:true,server_name:"www.bing.com",alpn:["h3"],certificate_path:"/etc/hammer-sb/cert.pem",key_path:"/etc/hammer-sb/key.pem"}}]' \
       "$tmp_inbounds" > "${tmp_inbounds}.tmp" && mv "${tmp_inbounds}.tmp" "$tmp_inbounds"

    jq --arg port "$p_tc" --arg uuid "$uuid" \
       '. += [{type:"tuic",tag:"in-tc",listen:"::",listen_port:($port|tonumber),users:[{uuid:$uuid,password:$uuid}],congestion_control:"bbr",tls:{enabled:true,server_name:"www.bing.com",alpn:["h3"],certificate_path:"/etc/hammer-sb/cert.pem",key_path:"/etc/hammer-sb/key.pem"}}]' \
       "$tmp_inbounds" > "${tmp_inbounds}.tmp" && mv "${tmp_inbounds}.tmp" "$tmp_inbounds"

    jq --arg port "$p_an" --arg uuid "$uuid" \
       '. += [{type:"anytls",tag:"in-an",listen:"::",listen_port:($port|tonumber),users:[{name:"user",password:$uuid}],tls:{enabled:true,server_name:"www.bing.com",certificate_path:"/etc/hammer-sb/cert.pem",key_path:"/etc/hammer-sb/key.pem"}}]' \
       "$tmp_inbounds" > "${tmp_inbounds}.tmp" && mv "${tmp_inbounds}.tmp" "$tmp_inbounds"

    # 本地混合代理，仅用于本机检测 WARP 出口 IP。
    local mixed_port=$(shuf -i 20000-30000 -n 1)
    jq --arg port "$mixed_port" \
       '. += [{type:"mixed",tag:"in-mixed",listen:"127.0.0.1",listen_port:($port|tonumber)}]' \
       "$tmp_inbounds" > "${tmp_inbounds}.tmp" && mv "${tmp_inbounds}.tmp" "$tmp_inbounds"
    echo "MIXED=$mixed_port" >> "$PORTS_CONF"

    # Clash API 控制端口（随机避免与其他服务冲突，如 cockpit 默认占 9090）
    chooseport; local clash_port="$port"
    echo "CLASH_API=$clash_port" >> "$PORTS_CONF"

    # --- 构建 outbounds: 只有 direct + block (WARP 由选项7添加) ---
    jq -n '[{type:"direct",tag:"direct"},{type:"block",tag:"block"}]' > "$tmp_outbounds"

    # --- 构建 route rules ---
    jq -n '[]' > "$tmp_rules"

    # 协议嗅探：`{protocol:"dns",action:"sniff"}` 在 sing-box 1.11+ 规则动作模型里是「匹配 DNS 协议条件」，
    # 嗅探尚未执行时 protocol 恒为空 → 永远匹配不上，导致整条嗅探从未运行。
    # 正确写法是无条件 action:"sniff"，写在路由规则首位，先于一切域名/分流规则执行。
    jq '. += [{action:"sniff"}]' \
       "$tmp_rules" > "${tmp_rules}.tmp" && mv "${tmp_rules}.tmp" "$tmp_rules"

    # 不在服务端放 CN 直连规则集：本机 final 本来就是 direct，CN 直连由客户端订阅规则负责。
    # 远程 rule-set 额外增加启动时去 GitHub 拉取失败的启动风险（sing-box 1.11+ 阻塞拉 rule_set）。

    # --- 组装完整配置 ---
    jq -n \
       --slurpfile inbounds "$tmp_inbounds" \
       --slurpfile outbounds "$tmp_outbounds" \
       --slurpfile rules "$tmp_rules" \
       --arg clash_port "$clash_port" \
       '{
         log:{level:"info",timestamp:true},
         inbounds: $inbounds[0],
         outbounds: $outbounds[0],
         route: {
           rules: $rules[0],
           final:"direct",
           auto_detect_interface:true
         },
         experimental:{
           cache_file:{enabled:true,path:"/etc/hammer-sb/cache.db"},
           clash_api:{external_controller:("127.0.0.1:" + $clash_port)},
           v2ray_api:{listen:"127.0.0.1:8080",stats:{enabled:true,users:[]}}
         }
       }' > "$BASE_CONF"

    rm -f "$tmp_inbounds" "$tmp_outbounds" "$tmp_rules"

    # 证书
    openssl req -x509 -nodes -newkey ec:<(openssl ecparam -name prime256v1) -keyout /etc/hammer-sb/key.pem -out /etc/hammer-sb/cert.pem -days 3650 -subj "/CN=www.bing.com" >/dev/null 2>&1

    # 初始化空 WARP 池
    echo "[]" > /etc/hammer-sb/warp_pool.json
    cp "$BASE_CONF" /etc/hammer-sb/config.json

    # 启动服务
    if systemctl is-active --quiet hammer-sb 2>/dev/null; then
        systemctl reload hammer-sb
    else
        systemctl start hammer-sb
    fi
    [[ -x /etc/hammer-sb/subscription_manager.py ]] && python3 /etc/hammer-sb/subscription_manager.py reconcile || true

    # 打印报告
    fetch_ip
    local c_addr=$(get_client_addr)
    local c_p1=$(get_client_port "$p_vl")
    local c_p2=$(get_client_port "$p_vm")
    local c_p3=$(get_client_port "$p_hy")
    local c_p4=$(get_client_port "$p_tc")
    local c_p5=$(get_client_port "$p_an")
    log_info "五协议配置完成！"
    echo -e "${blue}======================================${plain}"
    echo -e "${green}   大锤-已为您开通 5 协议     ${plain}"
    echo -e "${blue}======================================${plain}"
    echo -e "${yellow}🚀【 Vless-Reality 】${plain}端口:${green}$c_p1${plain}  Reality域名伪装地址:${green}apple.com${plain}"
    echo -e "${yellow}🚀【   Vmess-ws    】${plain}端口:${green}$c_p2${plain}  证书形式:自签证书(TLS)  Argo状态:未开启"
    echo -e "${yellow}🚀【  Hysteria-2   】${plain}端口:${green}$c_p3${plain}  证书形式:自签证书"
    echo -e "${yellow}🚀【    Tuic-v5    】${plain}端口:${green}$c_p4${plain}  证书形式:自签证书"
    echo -e "${yellow}🚀【    Anytls     】${plain}端口:${green}$c_p5${plain}  证书形式:自签证书"
    echo -e "${blue}======================================${plain}"
    echo -e "${green}--- 节点链接 ---${plain}"
    echo -e "Vless-Reality: ${yellow}vless://$uuid@$c_addr:$c_p1?encryption=none&flow=xtls-rprx-vision&security=reality&sni=apple.com&fp=chrome&pbk=$pub_key&sid=$short_id&type=tcp#大锤-VL${plain}"
    echo -e "Vmess-WS-TLS:  ${yellow}vmess://$(echo -n "{\"v\":\"2\",\"ps\":\"大锤-VM\",\"add\":\"$c_addr\",\"port\":\"$c_p2\",\"id\":\"$uuid\",\"aid\":\"0\",\"scy\":\"auto\",\"net\":\"ws\",\"path\":\"/hammer-vm\",\"tls\":\"tls\",\"sni\":\"www.bing.com\",\"alpn\":\"http/1.1\",\"allowInsecure\":\"1\"}" | base64 | tr -d '\n')${plain}"
    echo -e "Hysteria2:     ${yellow}hysteria2://$uuid@$c_addr:$c_p3?security=tls&insecure=1&sni=www.bing.com&alpn=h3#大锤-HY${plain}"
    echo -e "Tuic v5:       ${yellow}tuic://$uuid:$uuid@$c_addr:$c_p4?sni=www.bing.com&insecure=1&congestion_control=bbr&alpn=h3#大锤-TC${plain}"
    echo -e "AnyTLS:        ${yellow}anytls://$uuid@$c_addr:$c_p5?sni=www.bing.com&insecure=1#大锤-AN${plain}"
    echo -e "${blue}======================================${plain}"
    echo -e "${yellow}下一步: 通过选项7创建WARP池，域名分流和直连节点将自动生效${plain}"
    [[ "$c_addr" != "$pub_ip" ]] && echo -e "客户端地址映射: ${yellow}${c_addr}${plain} (公网IP: ${pub_ip})"
}

# WARP 出口配置更新：更新内部 WARP endpoint 和路由规则（支持按域名精准分流）
update_config_with_warp() {
    local config="/etc/hammer-sb/config.json"
    local base="/etc/hammer-sb/base_config.json"

    if [[ ! -f "$config" ]]; then
        log_error "请先通过选项3初始化五协议配置。"
        return 1
    fi

    # 0. 询问域名分流策略
    local warp_domains=""
    local pkg_rec="openai.com,chatgpt.com,oaistatic.com,oaiusercontent.com,google.com,googleapis.com,googleusercontent.com,gstatic.com,gemini.google.com,proactivebackend-pa.googleapis.com,alkalimakersuite-pa.clients6.google.com,anthropic.com,claude.ai,netflix.com,netflix.net,nflximg.net,nflxvideo.net,disneyplus.com,spotify.com"
    if [[ -f "$DOMAIN_CONF" ]]; then
        warp_domains=$(cat "$DOMAIN_CONF" | tr -d '\n')
        echo -e "当前分流域名: ${yellow}${warp_domains}${plain}"
        read -p "是否修改？输入新域名或回车保持: " new_domains
        [[ -n "$new_domains" ]] && warp_domains="$new_domains"
    else
        echo ""
        echo -e "${yellow}WARP 域名分流策略 (哪些域名走 WARP 出口，其余原生直连):${plain}"
        echo -e "  [回车直接确认]: 自动应用【全套 AI + 流媒体预设】(OpenAI/ChatGPT + Gemini + Claude + Netflix/Disney+)"
        echo -e "  [输入 custom]: 输入自定义域名 (如 openai.com,gemini.google.com)"
        echo -e "  [输入 all]: 全局所有流量走 WARP"
        read -p "请选择 (直接回车应用推荐预设): " domain_choice
        if [[ -z "$domain_choice" ]]; then
            warp_domains="$pkg_rec"
        elif [[ "$domain_choice" == "all" ]]; then
            warp_domains=""
        else
            warp_domains="$domain_choice"
        fi
    fi
    echo "$warp_domains" > "$DOMAIN_CONF"

    # 1. 注册/生成单路 WARP 出口凭证
    generate_warp_pool 1

    # 检查 WARP 池是否有效
    local pool_len=$(jq 'length' /etc/hammer-sb/warp_pool.json 2>/dev/null || echo 0)
    if [[ "$pool_len" -eq 0 ]]; then
        log_error "WARP 凭据生成失败，配置未更新。"
        return 1
    fi

    # 2. 清理旧的 WARP 相关配置 (endpoints + outbounds + inbounds + rules)
    if jq -e '.endpoints' "$config" >/dev/null 2>&1; then
        jq 'del(.endpoints[] | select(.tag | startswith("warp-pool-") or startswith("warp-wg-")))' \
           "$config" > "${config}.tmp" && mv "${config}.tmp" "$config"
    fi
    # 清理 outbounds (用 map select 避免 jq 语法不稳)
    jq '.outbounds = [.outbounds[] | select((.tag == "Warp-Pool" or (.tag | startswith("warp-"))) | not)]' \
       "$config" > "${config}.tmp" && mv "${config}.tmp" "$config"
    # 清理旧 WARP 域名分流规则：只删本模块管理的规则（.outbound == "Warp-Pool"），
    # 不能按 .domain? 全删——会把 sniff/DNS 或其他用户自定义域名规则一并抹掉
    jq '.route.rules = [.route.rules[]? | select((.outbound? // "") != "Warp-Pool")]' \
       "$config" > "${config}.tmp" && mv "${config}.tmp" "$config"

    # 3. 合并 WARP endpoints
    local wg_endpoints=$(cat /etc/hammer-sb/warp_pool.json)
    if jq -e '.endpoints' "$config" >/dev/null 2>&1; then
        jq --argjson eps "$wg_endpoints" \
           '.endpoints += $eps' "$config" > "${config}.tmp" && mv "${config}.tmp" "$config"
    else
        jq --argjson eps "$wg_endpoints" \
           '. + {endpoints:$eps}' "$config" > "${config}.tmp" && mv "${config}.tmp" "$config"
    fi

    # 4. 添加 Warp-Pool selector outbound
    jq '.outbounds += [{type:"selector",tag:"Warp-Pool",outbounds:["warp-pool-1"]}]' \
       "$config" > "${config}.tmp" && mv "${config}.tmp" "$config"

    # 5. 清理旧的全局入站走 WARP 规则（只清指向 Warp-Pool 的入站规则，保留其它入站策略）
    jq '.route.rules = [.route.rules[]? | select(((.outbound? // "") != "Warp-Pool") or ((.inbound? // null) == null))]' \
       "$config" > "${config}.tmp" && mv "${config}.tmp" "$config"

    # 保证 sniff 规则始终在首位（旧配置升级上来时可能还是坏的 protocol:dns 规则）
    jq '
      .route.rules = (
        [{action:"sniff"}] +
        [.route.rules[]? | select((.action? != "sniff") and ((.protocol? // "") != "dns")) and ((.protocol? // "") != "dns")]
      )
    ' "$config" > "${config}.tmp" && mv "${config}.tmp" "$config"

    if [[ -n "$warp_domains" ]]; then
        # 存在分流域名：domain_suffix 已覆盖主域与子域，不必再叠一份完全重复的 domain 列表
        local domain_json=$(echo "$warp_domains,cloudflare-dns.com" | tr ',' '\n' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//' | sed '/^$/d' | sort -u | jq -R . | jq -sc .)
        jq --argjson domains "$domain_json" \
           '.route.rules += [{domain_suffix:$domains,outbound:"Warp-Pool"}]' \
           "$config" > "${config}.tmp" && mv "${config}.tmp" "$config"
    else
        # 留空未配置分流域名：设置全部公网入站走 Warp-Pool
        jq '.route.rules += [{inbound:["in-vl","in-vm","in-hy","in-tc","in-an","in-mixed"],outbound:"Warp-Pool"}]' \
           "$config" > "${config}.tmp" && mv "${config}.tmp" "$config"
    fi

    # 6. 同步 base_config
    cp "$config" "$base"

    # 7. 验证并启动
    if $SB_BINARY_PATH check -c "$config" 2>/dev/null; then
        if systemctl is-active --quiet hammer-sb 2>/dev/null; then
            systemctl reload hammer-sb
        else
            systemctl start hammer-sb
        fi
        log_info "WARP 出口已更新，分流配置已生效！"
    else
        log_error "配置验证失败，请检查。"
        $SB_BINARY_PATH check -c "$config"
        return 1
    fi
}

# 静默配置重生成 (从 protocols.conf 读取状态，无交互)
generate_config_silent() {
    local pf="/etc/hammer-sb/protocols.conf"
    if [[ ! -f "$pf" ]]; then
        log_error "协议状态文件不存在，无法静默重载。"
        return 1
    fi
    if [[ ! -f "$BASE_CONF" ]]; then
        log_error "基础配置文件不存在，请先执行全量初始化。"
        return 1
    fi

    log_info "正在根据协议状态静默重组配置..."

    local config="/etc/hammer-sb/config.json"
    local vl=$(grep '^VL=' "$pf" | cut -d= -f2)
    local vm=$(grep '^VM=' "$pf" | cut -d= -f2)
    local hy=$(grep '^HY=' "$pf" | cut -d= -f2)
    local tc=$(grep '^TC=' "$pf" | cut -d= -f2)
    local an=$(grep '^AN=' "$pf" | cut -d= -f2)

    local cache="/etc/hammer-sb/disabled_inbounds.json"
    [[ -s "$cache" ]] || echo '{}' > "$cache"
    cp "$config" "${config}.tmp" || return 1

    local spec tag state port_key saved port_value
    for spec in "in-vl:$vl:VL" "in-vm:$vm:VM" "in-hy:$hy:HY" "in-tc:$tc:TC" "in-an:$an:AN"; do
        IFS=: read -r tag state port_key <<< "$spec"
        if [[ "$state" == "0" ]]; then
            saved=$(jq -c --arg tag "$tag" '.inbounds[] | select(.tag==$tag)' "${config}.tmp" | head -n1)
            if [[ -n "$saved" ]]; then
                jq --arg tag "$tag" --argjson node "$saved" '.[$tag]=$node' "$cache" > "${cache}.tmp" && mv "${cache}.tmp" "$cache"
                jq --arg tag "$tag" '.inbounds = [.inbounds[] | select(.tag != $tag)]' "${config}.tmp" > "${config}.next" && mv "${config}.next" "${config}.tmp"
            fi
        elif ! jq -e --arg tag "$tag" '.inbounds[] | select(.tag==$tag)' "${config}.tmp" >/dev/null; then
            saved=$(jq -c --arg tag "$tag" '.[$tag] // empty' "$cache")
            [[ -n "$saved" ]] || saved=$(jq -c --arg tag "$tag" '.inbounds[] | select(.tag==$tag)' "$BASE_CONF" | head -n1)
            if [[ -z "$saved" ]]; then
                rm -f "${config}.tmp"
                log_error "无法恢复协议入站: $tag"
                return 1
            fi
            port_value=$(grep "^${port_key}=" "$PORTS_CONF" 2>/dev/null | cut -d= -f2)
            [[ "$port_value" =~ ^[0-9]+$ ]] && saved=$(jq --argjson port "$port_value" '.listen_port=$port' <<< "$saved")
            jq --argjson node "$saved" '.inbounds += [$node]' "${config}.tmp" > "${config}.next" && mv "${config}.next" "${config}.tmp"
            jq --arg tag "$tag" 'del(.[$tag])' "$cache" > "${cache}.tmp" && mv "${cache}.tmp" "$cache"
        fi
    done

    if /usr/local/bin/sing-box check -c "${config}.tmp"; then
        mv "${config}.tmp" "$config"
        if [[ -x /etc/hammer-sb/subscription_manager.py ]]; then
            python3 /etc/hammer-sb/subscription_manager.py reconcile || return 1
        else
            systemctl reload hammer-sb 2>/dev/null || systemctl start hammer-sb
        fi
        log_info "协议配置已更新并热重载。"
    else
        rm -f "${config}.tmp"
        log_error "协议配置校验失败，未应用修改。"
        return 1
    fi
}
