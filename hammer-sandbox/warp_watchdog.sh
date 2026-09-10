#!/bin/bash

# [大锤sand-box] WARP 智能健康巡检与自动容灾更换脚本 (WARP Health Watchdog)
# 逻辑: 探测 Gemini / Google / WARP 网络通道状态
# 若检测正常 -> 保持当前 IP 不变，保障会话与稳定性
# 若检测异常（被风控拦截/超时/地区受限） -> 自动触发更换全新 WARP IP 并热重载

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/core.sh" 2>/dev/null || source /root/hammer-sandbox/core.sh 2>/dev/null || source /etc/hammer-sb/core.sh 2>/dev/null
source "$SCRIPT_DIR/warp_pool.sh" 2>/dev/null || source /root/hammer-sandbox/warp_pool.sh 2>/dev/null || source /etc/hammer-sb/warp_pool.sh 2>/dev/null

MIXED_PORT=$(grep '^MIXED=' /etc/hammer-sb/ports.conf 2>/dev/null | cut -d= -f2)
LOG_FILE="/var/log/hammer-warp-watchdog.log"

log_watchdog() {
    local msg="[$(date '+%Y-%m-%d %H:%M:%S')] $1"
    echo "$msg" >> "$LOG_FILE"
    if [[ -f "$LOG_FILE" ]] && [[ $(wc -l < "$LOG_FILE") -gt 500 ]]; then
        tail -n 300 "$LOG_FILE" > "${LOG_FILE}.tmp" && mv "${LOG_FILE}.tmp" "$LOG_FILE"
    fi
}

# 检查 WARP 是否启用
if [[ ! -f /etc/hammer-sb/warp_pool.json ]] || [[ $(jq 'length' /etc/hammer-sb/warp_pool.json 2>/dev/null || echo 0) -eq 0 ]]; then
    exit 0
fi

if [[ -z "$MIXED_PORT" ]]; then
    exit 0
fi

# 执行探测
is_healthy=1
reason=""

# 1. 探测 WARP 基础链路 (Cloudflare 内部探针)
trace_res=$(curl -s4m5 -x http://127.0.0.1:$MIXED_PORT https://cloudflare-dns.com/cdn-cgi/trace 2>/dev/null)
warp_st=$(echo "$trace_res" | grep -oP 'warp=\K[a-z]+')
if [[ "$warp_st" != "on" ]]; then
    is_healthy=0
    reason="WARP 内部链路断开 (trace status: ${warp_st:-timeout})"
fi

# 2. 探测 Gemini 目标连通与地区风控状态
if [[ $is_healthy -eq 1 ]]; then
    gemini_res=$(curl -s4m7 -x http://127.0.0.1:$MIXED_PORT -A "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/128.0.0.0 Safari/537.36" -i "https://gemini.google.com/app" 2>&1)
    if echo "$gemini_res" | grep -qi "location:.*google.com/sorry"; then
        is_healthy=0
        reason="Google 触发风控拦截验证码 (Sorry Challenge)"
    elif echo "$gemini_res" | grep -qi -E "not supported in your country|unsupported_country"; then
        is_healthy=0
        reason="Gemini 返回地区不受支持"
    elif ! echo "$gemini_res" | grep -qi "HTTP/"; then
        is_healthy=0
        reason="Gemini 连接超时或网络失败"
    fi
fi

# 3. 根据检测结果决策
if [[ $is_healthy -eq 1 ]]; then
    warp_ip=$(echo "$trace_res" | grep -oP 'ip=\K[0-9.]+')
    warp_loc=$(echo "$trace_res" | grep -oP 'loc=\K[A-Z]+')
    log_watchdog "巡检正常: WARP IP [${warp_ip:-N/A} (${warp_loc:-N/A})] 访问 Gemini 畅通，无需更换。"
else
    log_watchdog "巡检异常: $reason。正在自动申请更换 WARP 出口 IP..."
    bash "$SCRIPT_DIR/warp_rotate.sh" >> "$LOG_FILE" 2>&1
    sleep 2
    new_trace=$(curl -s4m5 -x http://127.0.0.1:$MIXED_PORT https://cloudflare-dns.com/cdn-cgi/trace 2>/dev/null)
    new_ip=$(echo "$new_trace" | grep -oP 'ip=\K[0-9.]+')
    new_loc=$(echo "$new_trace" | grep -oP 'loc=\K[A-Z]+')
    log_watchdog "容灾完成: 已切换至新 IP [${new_ip:-N/A} (${new_loc:-N/A})]。"
fi
