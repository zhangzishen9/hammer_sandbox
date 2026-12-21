#!/bin/bash

# [大锤sand-box] WARP 智能健康巡检与自动容灾更换脚本 (WARP Health Watchdog)
# 逻辑: 探测 Gemini / Google / WARP 网络通道状态
# 若检测正常 -> 保持当前 IP 不变，保障会话与稳定性
# 若检测异常（被风控拦截/超时/地区受限） -> 自动触发更换全新 WARP 出口 IP 并热重载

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

# 防止定时任务重叠执行（一次接入点优选可能需要几十秒）
if command -v flock >/dev/null 2>&1; then
    exec 9>/var/lock/hammer-warp-watchdog.lock
    flock -n 9 || exit 0
fi

# 执行探测（瞬时抖动重试一次，避免像历史日志那样把偶发 timeout 误判为封禁而空转）
is_healthy=1
reason=""
trace_res=""
warp_st=""
trace_attempt=0
while [[ $trace_attempt -lt 2 ]]; do
    trace_res=$(curl -s4 -m 5 -x "http://127.0.0.1:${MIXED_PORT}" https://cloudflare-dns.com/cdn-cgi/trace 2>/dev/null)
    warp_st=$(echo "$trace_res" | grep -oP '^warp=\K[a-z]+' | head -1)
    [[ "$warp_st" == "on" ]] && break
    trace_attempt=$((trace_attempt + 1))
    sleep 2
done
if [[ "$warp_st" != "on" ]]; then
    is_healthy=0
    reason="WARP 内部链路断开 (trace status: ${warp_st:-timeout})"
fi

# 探测 Gemini 目标连通与地区风控状态
if [[ $is_healthy -eq 1 ]]; then
    gstat=""
    g_attempt=0
    while [[ $g_attempt -lt 2 ]]; do
        gstat=$(gemini_status_via_proxy "$MIXED_PORT")
        [[ "$gstat" != "TIMEOUT" ]] && break
        g_attempt=$((g_attempt + 1))
        sleep 2
    done
    case "$gstat" in
        OK) ;;
        BLOCKED)
            is_healthy=0
            reason="Google 触发风控拦截验证码 (Sorry Challenge)" ;;
        REGION)
            is_healthy=0
            reason="Gemini 返回地区不受支持" ;;
        *)
            is_healthy=0
            reason="Gemini 连接超时或网络失败 (${gstat:-timeout})" ;;
    esac
fi

old_ip=$(echo "$trace_res" | grep -oP '^ip=\K[0-9a-fA-F:.]+' | head -1)
old_loc=$(echo "$trace_res" | grep -oP '^loc=\K[A-Z]+' | head -1)

# 根据检测结果决策
if [[ $is_healthy -eq 1 ]]; then
    log_watchdog "巡检正常: WARP IP [${old_ip:-N/A} (${old_loc:-N/A})] 访问 Gemini 畅通，无需更换。"
else
    log_watchdog "巡检异常: $reason。正在自动更换 WARP 出口 IP..."
    bash "$SCRIPT_DIR/warp_rotate.sh" >> "$LOG_FILE" 2>&1
    sleep 2
    new_trace=$(curl -s4 -m 5 -x "http://127.0.0.1:${MIXED_PORT}" https://cloudflare-dns.com/cdn-cgi/trace 2>/dev/null)
    new_ip=$(echo "$new_trace" | grep -oP '^ip=\K[0-9a-fA-F:.]+' | head -1)
    new_loc=$(echo "$new_trace" | grep -oP '^loc=\K[A-Z]+' | head -1)
    if [[ -n "$new_ip" && "$new_ip" != "$old_ip" ]]; then
        log_watchdog "容灾完成: ${old_ip:-N/A} -> [${new_ip} (${new_loc:-N/A})]。"
    elif [[ -n "$new_ip" ]]; then
        log_watchdog "容灾结束: 出口 IP 仍为 [${new_ip} (${new_loc:-N/A})]（未找到不同出口，已保留可用接入点）。"
    else
        log_watchdog "容灾结束: 新出口探测失败，已按 rotate 日志回滚或待下次巡检重试。"
    fi
fi
