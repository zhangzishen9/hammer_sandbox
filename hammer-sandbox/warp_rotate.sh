#!/bin/bash

# [大锤sand-box] WARP IP 更换/旋转脚本 (WARP IP Rotator)
# 参考社区优选方案：不再只对固定 engage.cloudflareclient.com:2408 重新注册账号，
# 而是重新申请凭据 -> 真实握手优选可用接入点 -> 校验出口 IP 已变化且 Gemini 可用
# -> 写入配置并热重载 -> 通过生产 mixed 端口复核；失败则自动回滚。

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/core.sh" 2>/dev/null || source /root/hammer-sandbox/core.sh 2>/dev/null || source /etc/hammer-sb/core.sh 2>/dev/null
source "$SCRIPT_DIR/warp_pool.sh" 2>/dev/null || source /root/hammer-sandbox/warp_pool.sh 2>/dev/null || source /etc/hammer-sb/warp_pool.sh 2>/dev/null

BASE_DIR="/etc/hammer-sb"
WARP_POOL_CONF="$BASE_DIR/warp_pool.json"
CONFIG_FILE="$BASE_DIR/config.json"
MIXED_PORT=$(grep '^MIXED=' /etc/hammer-sb/ports.conf 2>/dev/null | cut -d= -f2)

log_info "------------------------------------------"
log_info "正在优选新的 WARP 接入点以更换出口 IP..."

if [[ ! -f "$WARP_POOL_CONF" ]]; then
    log_error "未发现 WARP 配置文件，请先在菜单中开启 WARP。"
    exit 1
fi

# 记录当前生产出口 IP（用于尽量换到不同出口，避免原地打转）
old_ip=""
if [[ -n "$MIXED_PORT" ]]; then
    old_trace=$(curl -s4 -m 5 -x "http://127.0.0.1:${MIXED_PORT}" https://cloudflare-dns.com/cdn-cgi/trace 2>/dev/null)
    old_ip=$(echo "$old_trace" | grep -oP '^ip=\K[0-9a-fA-F:.]+' | head -1)
fi
log_info "当前 WARP 出口 IP: ${old_ip:-未知}"

# 备份，任何一步失败都回滚，避免把用户代理配置弄坏
backup_suffix=".bak.rotate.$$"
cp -a "$WARP_POOL_CONF" "${WARP_POOL_CONF}${backup_suffix}" 2>/dev/null || true
[[ -f "$CONFIG_FILE" ]] && cp -a "$CONFIG_FILE" "${CONFIG_FILE}${backup_suffix}" 2>/dev/null || true
[[ -f "$BASE_DIR/base_config.json" ]] && cp -a "$BASE_DIR/base_config.json" "${BASE_DIR}/base_config.json${backup_suffix}" 2>/dev/null || true

cleanup_backups() {
    rm -f "${WARP_POOL_CONF}${backup_suffix}" "${CONFIG_FILE}${backup_suffix}" "${BASE_DIR}/base_config.json${backup_suffix}" 2>/dev/null || true
}

rollback() {
    log_error "$1，正在回滚到旧 WARP 配置..."
    [[ -f "${WARP_POOL_CONF}${backup_suffix}" ]] && mv -f "${WARP_POOL_CONF}${backup_suffix}" "$WARP_POOL_CONF"
    [[ -f "${CONFIG_FILE}${backup_suffix}" ]] && mv -f "${CONFIG_FILE}${backup_suffix}" "$CONFIG_FILE"
    [[ -f "${BASE_DIR}/base_config.json${backup_suffix}" ]] && mv -f "${BASE_DIR}/base_config.json${backup_suffix}" "$BASE_DIR/base_config.json"
    if [[ -f "$CONFIG_FILE" ]] && /usr/local/bin/sing-box check -c "$CONFIG_FILE" >/dev/null 2>&1; then
        systemctl reload hammer-sb 2>/dev/null || systemctl restart hammer-sb
    fi
    exit 1
}

# 1. 申请新凭据 + 优选接入点（最多尝试 2 组新凭据）
chosen=""
priv=""; ip6=""; res=""
for attempt in 1 2; do
    acc_info=$(register_warp_account) || acc_info=""
    if [[ -z "$acc_info" ]]; then
        log_error "WARP 新凭据申请失败 (第 ${attempt} 次)，跳过。"
        continue
    fi
    priv=$(echo "$acc_info" | cut -d'|' -f1)
    ip6=$(echo "$acc_info" | cut -d'|' -f2)
    res=$(echo "$acc_info" | cut -d'|' -f3)
    log_info "已申请新凭据，正在探测可用接入点并校验 Gemini 状态 (第 ${attempt} 次)..."
    chosen=$(select_warp_endpoint_for_account "$priv" "$ip6" "$res" "$old_ip" "1")
    [[ -n "$chosen" ]] && break
    chosen=""
done

if [[ -z "$chosen" ]]; then
    rollback "未找到可用且出口已变化的 WARP 接入点"
fi

IFS='|' read -r ep exit_ip loc gstat <<< "$chosen"
log_info "候选接入点: ${ep} | 探测出口 IP: ${exit_ip:-N/A} (${loc:-?}) | Gemini: ${gstat}"

# 2. 写入 warp_pool.json (保持 warp-pool-1 结构)
if ! write_warp_pool_file "$priv" "$ip6" "$res" "$ep"; then
    rollback "更新本地 WARP 模板失败"
fi

# 3. 同步运行配置中的 endpoint，校验后重载
if [[ -f "$CONFIG_FILE" ]]; then
    jq --slurpfile pool "$WARP_POOL_CONF" \
       '.endpoints = ((.endpoints // []) | map(select((.tag // "") | (startswith("warp-pool-") | not)))) + $pool[0]' \
       "$CONFIG_FILE" > "$CONFIG_FILE.tmp" || rollback "合并 WARP endpoint 到 config.json 失败"
    if /usr/local/bin/sing-box check -c "$CONFIG_FILE.tmp" >/dev/null 2>&1; then
        mv "$CONFIG_FILE.tmp" "$CONFIG_FILE"
        cp "$CONFIG_FILE" "$BASE_DIR/base_config.json"
        systemctl reload hammer-sb 2>/dev/null || systemctl restart hammer-sb
    else
        rm -f "$CONFIG_FILE.tmp"
        rollback "轮换后的配置校验失败"
    fi
else
    rollback "未找到 ${CONFIG_FILE}"
fi

# 4. 通过生产 mixed 端口复核（避免 temp 探测通过、生产却未生效）
sleep 2
verify_trace=$(curl -s4 -m 5 -x "http://127.0.0.1:${MIXED_PORT}" https://cloudflare-dns.com/cdn-cgi/trace 2>/dev/null)
verify_ip=$(echo "$verify_trace" | grep -oP '^ip=\K[0-9a-fA-F:.]+' | head -1)
verify_warp=$(echo "$verify_trace" | grep -oP '^warp=\K[a-z]+' | head -1)
verify_gstat="SKIP"
if [[ "$verify_warp" == "on" ]]; then
    verify_gstat=$(gemini_status_via_proxy "$MIXED_PORT")
fi

if [[ "$verify_warp" != "on" || "$verify_gstat" == "BLOCKED" || "$verify_gstat" == "REGION" || "$verify_gstat" == "TIMEOUT" ]]; then
    rollback "新接入点生产复核未通过 (warp=${verify_warp:-timeout}, Gemini=${verify_gstat})"
fi

cleanup_backups
log_info "WARP IP 更换成功: ${old_ip:-未知} -> ${verify_ip:-未知} (${loc:-?}) | Gemini: ${verify_gstat}"
log_info "------------------------------------------"
