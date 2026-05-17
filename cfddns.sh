#!/bin/bash
# 请执行bash cfddns.sh

# ==============================================================================
# 脚本名称: cf-ddns-upsert.sh
# 描述: 自动更新/创建 Cloudflare DNS A 记录 (支持自动补全记录)
# ==============================================================================

# ------------------------------------------------------------------------------
# 1. 路径与环境初始化
# ------------------------------------------------------------------------------
BASE_DIR=$(cd "$(dirname "$0")" && pwd)
IP_FILE="$BASE_DIR/ip.txt"
ID_FILE="$BASE_DIR/cloudflare.ids"
LOG_FILE="$BASE_DIR/cloudflare.log"
ENV_FILE="/root/cfddns.env"

# ------------------------------------------------------------------------------
# 2. 配置参数 (默认预设)
# ------------------------------------------------------------------------------
auth_email="user@example.com"
auth_key="c2547eb745079dac9320b638f5e225cf483cc5cfdda41" # found in cloudflare account settings
zone_name="example.com"
record_name="www.example.com"
FORCE_DDNS="false"

# ------------------------------------------------------------------------------
# 3. 辅助函数与配置加载
# ------------------------------------------------------------------------------
log() {
    local msg="$1"
    local timestamp=$(date "+%Y-%m-%d %H:%M:%S")
    echo -e "[$timestamp] $msg" | tee -a "$LOG_FILE"
}

CONFIG_SOURCE="脚本内置预设参数"
[[ -f "$ENV_FILE" ]] && source "$ENV_FILE" && CONFIG_SOURCE="外部配置文件 ($ENV_FILE)"
FORCE_DDNS=$(echo "$FORCE_DDNS" | tr '[:upper:]' '[:lower:]')

# ------------------------------------------------------------------------------
# 4. 核心执行逻辑
# ------------------------------------------------------------------------------
log "--------------------------------------------------"
log "配置来源: $CONFIG_SOURCE"
log "检查目标: $record_name"

# 获取当前公网 IP
ip=$(curl -s --max-time 10 http://ipv4.icanhazip.com)
[[ -z "$ip" ]] && log "[错误] 无法获取公网 IP" && exit 1

# 状态对比 (强制模式除外)
if [[ "$FORCE_DDNS" != "true" && -f "$IP_FILE" ]]; then
    if [[ "$ip" == "$(cat "$IP_FILE")" ]]; then
        log "状态: IP 未改变 ($ip)，跳过。"
        exit 0
    fi
fi

# 获取 Zone ID
zone_identifier=$(curl -s -X GET "https://api.cloudflare.com/client/v4/zones?name=$zone_name" \
    -H "X-Auth-Email: $auth_email" -H "X-Auth-Key: $auth_key" \
    -H "Content-Type: application/json" | grep -Po '(?<="id":")[^"]*' | head -1)

[[ -z "$zone_identifier" ]] && log "[错误] 无法获取 Zone ID" && exit 1

# 获取 Record ID
record_identifier=$(curl -s -X GET "https://api.cloudflare.com/client/v4/zones/$zone_identifier/dns_records?name=$record_name" \
    -H "X-Auth-Email: $auth_email" -H "X-Auth-Key: $auth_key" \
    -H "Content-Type: application/json" | grep -Po '(?<="id":")[^"]*' | head -1)

# ------------------------------------------------------------------------------
# 5. 分支判断：更新(PUT) 或 创建(POST)
# ------------------------------------------------------------------------------
if [[ -n "$record_identifier" ]]; then
    # 场景 A: 记录存在，执行更新
    log "状态: 记录已存在 (ID: $record_identifier)，执行更新操作..."
    action_url="https://api.cloudflare.com/client/v4/zones/$zone_identifier/dns_records/$record_identifier"
    method="PUT"
else
    # 场景 B: 记录不存在，执行创建
    log "警告: 记录 $record_name 不存在，执行创建操作..."
    action_url="https://api.cloudflare.com/client/v4/zones/$zone_identifier/dns_records"
    method="POST"
fi

result=$(curl -s -X "$method" "$action_url" \
    -H "X-Auth-Email: $auth_email" -H "X-Auth-Key: $auth_key" \
    -H "Content-Type: application/json" \
    --data "{\"type\":\"A\",\"name\":\"$record_name\",\"content\":\"$ip\",\"ttl\":120,\"proxied\":false}")

# ------------------------------------------------------------------------------
# 6. 结果审计
# ------------------------------------------------------------------------------
if [[ "$result" == *"\"success\":true"* ]]; then
    log "[成功] 域名 $record_name 已同步为 $ip ($method 模式)"
    echo "$ip" > "$IP_FILE"
    # 更新缓存的 ID
    new_id=$(echo "$result" | grep -Po '(?<="id":")[^"]*' | head -1)
    echo "$zone_identifier" > "$ID_FILE"
    echo "$new_id" >> "$ID_FILE"
else
    log "[错误] 操作失败，API 返回: $result"
    # 如果是因为 ID 失效导致的失败，清理缓存
    [[ "$result" == *"81044"* ]] && rm -f "$ID_FILE"
    exit 1
fi
