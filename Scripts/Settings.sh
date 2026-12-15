#!/bin/bash
set -e

green() { echo -e "\033[32m$*\033[0m"; }
sq_escape() { printf "%s" "$1" | sed "s/'/'\\\\''/g"; }

UCI_DIR="./package/base-files/files/etc/uci-defaults"
BUILD_DIR="${BUILD_DIR:-$GITHUB_WORKSPACE}"
CONFIG_FILE="${CONFIG_FILE:-./.config}"

# ==================== 主题、系统页面修改 (源码级) ====================
green "=== 修改系统源码 ==="
sed -i "/attendedsysupgrade/d" $(find ./feeds/luci/collections -name "Makefile") 2>/dev/null || true
sed -i "s/luci-theme-bootstrap/luci-theme-$WRT_THEME/g" $(find ./feeds/luci/modules/luci-base -name "flash.js") 2>/dev/null || true

# ==================== WiFi SSID / 密码修改 (源码级) ====================
WIFI_SH=$(find ./target/linux/{mediatek/filogic,qualcommax} -path "*/uci-defaults/*set-wireless*" 2>/dev/null | head -n1)
WIFI_UC="./package/network/config/wifi-scripts/files/lib/wifi/mac80211.uc"
if [ -f "$WIFI_SH" ]; then
    sed -i "s/BASE_SSID='.*'/BASE_SSID='$WRT_SSID'/g" "$WIFI_SH" 2>/dev/null || true
    sed -i "s/BASE_WORD='.*'/BASE_WORD='$WRT_WORD'/g" "$WIFI_SH" 2>/dev/null || true
elif [ -f "$WIFI_UC" ]; then
    sed -i "s/ssid='.*'/ssid='$(sq_escape "$WRT_SSID")'/g" "$WIFI_UC" 2>/dev/null || true
    sed -i "s/key='.*'/key='$(sq_escape "$WRT_WORD")'/g" "$WIFI_UC" 2>/dev/null || true
fi

# ==================== LAN IP / 主机名修改 (源码级) ====================
CFG="./package/base-files/files/bin/config_generate"
sed -i "s/192\.168\.[0-9]*\.[0-9]*/$WRT_IP/g" "$CFG" 2>/dev/null || true
sed -i "s/hostname='.*'/hostname='$WRT_NAME'/g" "$CFG" 2>/dev/null || true

# ==================== 基础LuCI包 ====================
echo "CONFIG_PACKAGE_luci=y" >> "$CONFIG_FILE"
echo "CONFIG_PACKAGE_luci-i18n-zh-cn=y" >> "$CONFIG_FILE"
echo "CONFIG_PACKAGE_luci-theme-$WRT_THEME=y" >> "$CONFIG_FILE"
echo "CONFIG_PACKAGE_luci-app-$WRT_THEME-config=y" >> "$CONFIG_FILE"

# ==================== 私有配置加载 ====================
green "=== 加载私有配置 ==="
if [ -n "$GITHUB_WORKSPACE" ] && [ -f "$GITHUB_WORKSPACE/Config/PRIVATE.txt" ]; then
    green "📂 加载 PRIVATE.txt"
    cat "$GITHUB_WORKSPACE/Config/PRIVATE.txt" >> "$CONFIG_FILE"
fi
if [ -n "$WRT_PACKAGE" ]; then
    green "📦 追加自定义软件包"
    printf "%s\n" "$WRT_PACKAGE" | while IFS= read -r line; do
        [ -n "$line" ] && echo "$line" >> "$CONFIG_FILE"
    done
fi

# ==================== 精简禁用 ====================
green "=== 深度精简 ==="
DISABLE_LIST=(
    "CONFIG_PACKAGE_kmod-ifb"
    "CONFIG_PACKAGE_kmod-nss-ifb"
    "CONFIG_PACKAGE_sqm-scripts"
    "CONFIG_PACKAGE_sqm-scripts-nss"
    "CONFIG_PACKAGE_luci-app-sqm"
    "CONFIG_PACKAGE_luci-i18n-sqm-zh-cn"
    "CONFIG_PACKAGE_kmod-sched"
    "CONFIG_PACKAGE_kmod-sched-flower"
    "CONFIG_PACKAGE_kmod-usb-common"
    "CONFIG_PACKAGE_kmod-usb-core"
    "CONFIG_PACKAGE_kmod-usb-storage"
    "CONFIG_PACKAGE_kmod-usb-storage-extras"
    "CONFIG_PACKAGE_kmod-usb-storage-uas"
    "CONFIG_PACKAGE_kmod-usb-xhci-hcd"
    "CONFIG_PACKAGE_kmod-usb-dwc3"
    "CONFIG_PACKAGE_kmod-usb-dwc3-qcom"
    "CONFIG_PACKAGE_kmod-usb-roles"
    "CONFIG_PACKAGE_kmod-usb3"
    "CONFIG_PACKAGE_kmod-scsi-core"
    "CONFIG_PACKAGE_kmod-fs-exfat"
    "CONFIG_PACKAGE_kmod-fs-ntfs3"
    "CONFIG_PACKAGE_kmod-fs-vfat"
    "CONFIG_PACKAGE_ntfs3-mount"
    "CONFIG_PACKAGE_kmod-fs-ext4"
    "CONFIG_PACKAGE_kmod-fs-f2fs"
    "CONFIG_PACKAGE_f2fs-tools"
    "CONFIG_PACKAGE_f2fsck"
    "CONFIG_PACKAGE_mkf2fs"
    "CONFIG_PACKAGE_libf2fs6"
)
for item in "${DISABLE_LIST[@]}"; do
    sed -i "/^${item}=/d" "$CONFIG_FILE" 2>/dev/null || true
    echo "# ${item} is not set" >> "$CONFIG_FILE"
done
green "✅ 精简完成"

# ==================== 生成 uci-defaults (开机首次启动执行) ====================
mkdir -p "$UCI_DIR"

# 91 强制 Dnsmasq 转发给 SmartDNS
cat > "$UCI_DIR/91-dnsmasq-forward" << 'DNSMASQEOF'
#!/bin/sh
uci -q delete dhcp.@dnsmasq[0].server
uci -q add_list dhcp.@dnsmasq[0].server='127.0.0.1#6053'
uci set dhcp.@dnsmasq[0].noresolv='1'
uci set dhcp.@dnsmasq[0].localise_queries='1'
uci commit dhcp
exit 0
DNSMASQEOF
chmod +x "$UCI_DIR/91-dnsmasq-forward"


# 92 去除运营商 DNS 并自定义 WAN DNS
cat > "$UCI_DIR/92-wan-custom-dns" << 'WANDNSEOF'
#!/bin/sh
uci set network.wan.peerdns='0'
uci set network.wan6.peerdns='0'
uci set network.wan.dns='223.5.5.5 119.29.29.29'
uci set network.wan6.dns='223.5.5.5 119.29.29.29'
uci commit network
exit 0
WANDNSEOF
chmod +x "$UCI_DIR/92-wan-custom-dns"

# 93 WiFi 强制密码 + 清理 -95 参数
SAFE_SSID="$(sq_escape "$WRT_SSID")"
SAFE_PASS="$(sq_escape "$WRT_WORD")"
cat > "$UCI_DIR/93-wifi-config" << WIFIEOF
#!/bin/sh
for dev in \$(uci show wireless | grep "=wifi-device" | cut -d. -f2 | cut -d= -f1); do
    uci set wireless.\$dev.country='CN'
    uci set wireless.\$dev.disabled='0'
    uci -q delete wireless.\$dev.distance
    uci -q delete wireless.\$dev.antenna
    uci -q delete wireless.\$dev.txantenna
    uci -q delete wireless.\$dev.rxantenna
done
uci set wireless.radio0.channel='149' 2>/dev/null
uci set wireless.radio0.htmode='VHT80' 2>/dev/null
uci set wireless.radio1.channel='11' 2>/dev/null
uci set wireless.radio1.htmode='HT20' 2>/dev/null

for iface in \$(uci show wireless | grep "=wifi-iface" | cut -d. -f2 | cut -d= -f1); do
    uci set wireless.\$iface.ssid='${SAFE_SSID}'
    uci set wireless.\$iface.encryption='psk2+ccmp'
    uci set wireless.\$iface.key='${SAFE_PASS}'
    uci set wireless.\$iface.apsd='0'
    uci set wireless.\$iface.ieee80211r='0' 2>/dev/null
done
uci commit wireless
exit 0
WIFIEOF
chmod +x "$UCI_DIR/93-wifi-config"

# 94 SmartDNS 核心配置
cat > "$UCI_DIR/94-smartdns" << 'SMARTDNSEOF'
#!/bin/sh
[ -f /etc/config/smartdns ] || touch /etc/config/smartdns

uci -q batch <<-EOT
    set smartdns.@smartdns[0]=smartdns
    set smartdns.@smartdns[0].enabled='1'
    set smartdns.@smartdns[0].port='6053'
    set smartdns.@smartdns[0].auto_set_dnsmasq='1'
    set smartdns.@smartdns[0].tcp_server='1'
    set smartdns.@smartdns[0].ipv6_server='1'
    set smartdns.@smartdns[0].dualstack_ip_selection='0'
    set smartdns.@smartdns[0].serve_expired='1'
    set smartdns.@smartdns[0].cache_persist='1'
    set smartdns.@smartdns[0].cache_size='32768'
    set smartdns.@smartdns[0].min_ttl='60'
EOT

add_server() {
    local sec=$(uci add smartdns server)
    uci set smartdns.$sec.enabled='1'
    uci set smartdns.$sec.name="$1"
    uci set smartdns.$sec.ip="$2"
    uci set smartdns.$sec.type="$3"
    uci set smartdns.$sec.server_group="$4"
    uci set smartdns.$sec.exclude_default='1'
    if [ "$3" = "https" ] || [ "$3" = "tls" ]; then
        uci set smartdns.$sec.bootstrap_dns='223.5.5.5'
    fi
}

add_server 'ali'     '223.5.5.5'       'udp' 'cn'
add_server 'dnspod'  '119.29.29.29'    'udp' 'cn'
add_server 'baidu'   '180.76.76.76'    'udp' 'cn'

add_server 'ali-doh'     'https://dns.alidns.com/dns-query'       'https' 'cn'
add_server 'dnspod-doh'  'https://doh.pub/dns-query'              'https' 'cn'

add_server 'ali-dot'     '223.5.5.5:853'                          'tls' 'cn'
add_server 'dnspod-dot'  '119.29.29.29:853'                       'tls' 'cn'

cat > /etc/smartdns/custom.conf << 'CUSTOMEOF'
bootstrap-dns 223.5.5.5
speed-check-mode ping,tcp:443
max-reply-ip-num 3
timeout 300
retry 1
nameserver /cn/
CUSTOMEOF

uci commit smartdns
exit 0
SMARTDNSEOF
chmod +x "$UCI_DIR/94-smartdns"

# 95 关闭冲突的硬件加速 (给 NSS 让路)
cat > "$UCI_DIR/95-nss-guard" << 'GUARDEOF'
#!/bin/sh
uci -q set firewall.@defaults[0].flow_offloading='0'
uci -q set firewall.@defaults[0].flow_offloading_hw='0'
uci commit firewall
exit 0
GUARDEOF
chmod +x "$UCI_DIR/95-nss-guard"

# ==================== PBUF 自动适配 ====================
green "=== PBUF 自动配置 ==="
update_pbuf() {
    local pbuf_cfg="./package/kernel/mac80211/files/pbuf.uci"
    if [ -f "$pbuf_cfg" ]; then
        mem_total=$(grep MemTotal /proc/meminfo | awk '{print $2}')
        mem_mb=$((mem_total / 1024))
        if [ ${mem_mb} -le 400 ]; then
            sed -i "s/auto_scale '1'/auto_scale 'off'/g" "$pbuf_cfg" 2>/dev/null || true
        else
            sed -i "s/auto_scale 'off'/auto_scale '1'/g" "$pbuf_cfg" 2>/dev/null || true
        fi
        sed -i "s/scaling_governor 'performance'/scaling_governor 'schedutil'/g" "$pbuf_cfg" 2>/dev/null || true
        green "✅ PBUF 已适配"
    fi
}
update_pbuf

green "！"
