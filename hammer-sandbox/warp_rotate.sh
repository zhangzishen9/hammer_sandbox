#!/bin/bash

# [大锤sand-box] WARP IP 更换/旋转脚本 (WARP IP Rotator)
# 逻辑: 重新向 Cloudflare 申请凭证 -> 更新 warp-pool-1 -> 同步配置并平滑重载

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/core.sh" 2>/dev/null || source /root/hammer-sandbox/core.sh 2>/dev/null || source /etc/hammer-sb/core.sh 2>/dev/null
source "$SCRIPT_DIR/warp_pool.sh" 2>/dev/null || source /root/hammer-sandbox/warp_pool.sh 2>/dev/null || source /etc/hammer-sb/warp_pool.sh 2>/dev/null

BASE_DIR="/etc/hammer-sb"
WARP_POOL_CONF="$BASE_DIR/warp_pool.json"

log_info "------------------------------------------"
log_info "正在向 Cloudflare 申请全新凭据以更换 WARP IP..."

# 1. 检查配置文件是否存在
if [[ ! -f "$WARP_POOL_CONF" ]]; then
    log_error "未发现 WARP 配置文件，请先在菜单中开启 WARP。"
    exit 1
fi

# 2. 重新获取新的账号信息 (物理切 IP)
acc_info=$(register_warp_account)
if [[ $? -ne 0 || -z "$acc_info" ]]; then
    log_error "WARP 新凭据申请失败，跳过更换。"
    exit 1
fi

priv=$(echo "$acc_info" | cut -d'|' -f1)
ip6=$(echo "$acc_info" | cut -d'|' -f2)
res=$(echo "$acc_info" | cut -d'|' -f3)

# 3. 更新 warp_pool.json (保持 warp-pool-1 结构)
jq --arg priv "$priv" --arg ip6 "$ip6" --argjson res "$res" \
   '.[0].private_key = $priv |
    .[0].address = ["172.16.0.2/32", ($ip6 + "/128")] |
    .[0].peers[0].reserved = $res' "$WARP_POOL_CONF" > "$WARP_POOL_CONF.tmp" || {
    log_error "更新本地 WARP 模板失败"
    exit 1
}
mv "$WARP_POOL_CONF.tmp" "$WARP_POOL_CONF"

# 4. 同步运行配置中的 endpoint，校验后重载。
CONFIG_FILE="$BASE_DIR/config.json"
if [[ -f "$CONFIG_FILE" ]]; then
    jq --slurpfile pool "$WARP_POOL_CONF" \
       '.endpoints = ((.endpoints // []) | map(select(.tag | startswith("warp-pool-") | not))) + $pool[0]' \
       "$CONFIG_FILE" > "$CONFIG_FILE.tmp" || exit 1
    if /usr/local/bin/sing-box check -c "$CONFIG_FILE.tmp" >/dev/null 2>&1; then
        mv "$CONFIG_FILE.tmp" "$CONFIG_FILE"
        cp "$CONFIG_FILE" "$BASE_DIR/base_config.json"
        systemctl reload hammer-sb 2>/dev/null || systemctl restart hammer-sb
    else
        rm -f "$CONFIG_FILE.tmp"
        log_error "轮换后的配置校验失败，未重载服务。"
        exit 1
    fi
fi

log_info "WARP IP 更换成功，新出口已生效！"
log_info "------------------------------------------"

