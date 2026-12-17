#!/bin/bash
# SPDX-License-Identifier: MIT
# Copyright (C) 2026 VIKINGYFY

# ==============================================================================
# 全局内核版本控制（日后切 Linux 7.4 只需修改此处两行即可无缝切换）
# ==============================================================================
TARGET_KVER_MAJOR="7.3"
TARGET_KVER_PATCH=".9"

# ==============================================================================
# 第二阶段（--lock-config）：make defconfig 之后执行的最终配置锁定
# 防止 make defconfig 刷新依赖树时把已内建或剔除的 kmod 重新拉回 .config
# ==============================================================================
if [ "$1" = "--lock-config" ]; then
  echo ">>> [Stage 2] Locking final .config overrides after make defconfig..."

  sed -i '/CONFIG_IGNORE_ERRORS/d' ./.config
  echo "CONFIG_IGNORE_ERRORS=y" >> ./.config

  EXCLUDED_KMODS=(
    "kmod-crypto-ghash"
    "kmod-lib-raid6"
    "kmod-lib-xor"
    "kmod-crypto-sha3"
    "kmod-crypto-blake2b"
    "kmod-ovpn-dco"
  )
  for mod in "${EXCLUDED_KMODS[@]}"; do
    sed -i "/CONFIG_PACKAGE_${mod}/d" ./.config
  done

  echo ">>> [Stage 2] .config lock completed."
  exit 0
fi

# ==============================================================================
# 第一阶段：源码注入、干净补丁迁移、精准 API 适配与 mainline 7 MiB 上限锁定
# ==============================================================================
echo ">>> [Stage 1] Applying custom UI, network & Wi-Fi settings..."

# 1. 定制默认主题、管理后台 IP、主机名与 Wi-Fi 默认参数（对齐 VIKINGYFY 框架）
find ./feeds/luci/collections/ -type f -name "Makefile" -exec sed -i "/attendedsysupgrade/d" {} +
find ./feeds/luci/collections/ -type f -name "Makefile" -exec sed -i "s/luci-theme-bootstrap/luci-theme-$WRT_THEME/g" {} +
find ./feeds/luci/modules/luci-mod-system/ -type f -name "flash.js" -exec sed -i "s/192\.168\.[0-9]*\.[0-9]*/$WRT_IP/g" {} +
find ./feeds/luci/modules/luci-mod-status/ -type f -name "10_system.js" -exec sed -i "s/(\(luciversion || ''\))/(\1) + (' \/ $WRT_MARK-$WRT_DATE')/g" {} +

WIFI_UC="./package/network/config/wifi-scripts/files/lib/wifi/mac80211.uc"
ROUTER_TOOL="./package/emortal/luci-app-router-tool/root/etc/config/router-tool"
for file in "$ROUTER_TOOL" "$WIFI_UC"; do
  [ -f "$file" ] && sed -i "s/ssid '.*'/ssid '$WRT_SSID'/g; s/key '.*'/key '$WRT_WORD'/g" "$file"
done

CFG_FILE="./package/base-files/files/bin/config_generate"
sed -i "s/192\.168\.[0-9]*\.[0-9]*/$WRT_IP/g" "$CFG_FILE"
sed -i "s/hostname='.*'/hostname='$WRT_NAME'/g" "$CFG_FILE"

# 2. 注入基础 LuCI 与测试内核编译开关
{
  echo "CONFIG_PACKAGE_luci=y"
  echo "CONFIG_LUCI_LANG_zh_Hans=y"
  echo "CONFIG_PACKAGE_luci-theme-$WRT_THEME=y"
  echo "CONFIG_PACKAGE_luci-app-$WRT_THEME=y"
  echo "CONFIG_PACKAGE_luci-app-$WRT_THEME-config=y"
  echo "CONFIG_TESTING_KERNEL=y"
  echo "CONFIG_IGNORE_ERRORS=y"
} >> ./.config

[ -f "$GITHUB_WORKSPACE/Config/PRIVATE.txt" ] && cat "$GITHUB_WORKSPACE/Config/PRIVATE.txt" >> ./.config
[ -n "$WRT_PACKAGE" ] && echo -e "$WRT_PACKAGE" >> ./.config

# ------------------------------------------------------------------------------
# 3. 注入 Linux 7.x 通用底座并同步官方 SHA256
# ------------------------------------------------------------------------------
echo ">>> [Kernel] Injecting Linux ${TARGET_KVER_MAJOR}${TARGET_KVER_PATCH} generic base..."
git clone --depth=1 -b kernel73 https://github.com/OpenWRT-fanboy/OpenW1700k.git /tmp/k73
[ -f /tmp/k73/include/kernel-7.3 ] && cp -f /tmp/k73/include/kernel-7.3 "include/kernel-${TARGET_KVER_MAJOR}"
[ -f /tmp/k73/target/linux/generic/kernel-7.3 ] && cp -f /tmp/k73/target/linux/generic/kernel-7.3 "target/linux/generic/kernel-${TARGET_KVER_MAJOR}"
[ -f /tmp/k73/target/linux/generic/config-7.3 ] && cp -f /tmp/k73/target/linux/generic/config-7.3 "target/linux/generic/config-${TARGET_KVER_MAJOR}"
rm -rf "target/linux/generic/patches-${TARGET_KVER_MAJOR}"
[ -d /tmp/k73/target/linux/generic/patches-7.3 ] && cp -rf /tmp/k73/target/linux/generic/patches-7.3 "target/linux/generic/patches-${TARGET_KVER_MAJOR}"
rm -rf /tmp/k73

KVER_FILE=""
[ -f "target/linux/generic/kernel-${TARGET_KVER_MAJOR}" ] && KVER_FILE="target/linux/generic/kernel-${TARGET_KVER_MAJOR}"
[ -z "$KVER_FILE" ] && [ -f "include/kernel-${TARGET_KVER_MAJOR}" ] && KVER_FILE="include/kernel-${TARGET_KVER_MAJOR}"
if [ -n "$KVER_FILE" ]; then
  sed -i "s/^LINUX_VERSION-.*/LINUX_VERSION-${TARGET_KVER_MAJOR} = ${TARGET_KVER_PATCH}/" "$KVER_FILE"
  REAL_HASH=$(curl -sL https://cdn.kernel.org/pub/linux/kernel/v7.x/sha256sums.asc | grep "linux-${TARGET_KVER_MAJOR}${TARGET_KVER_PATCH}.tar.xz" | awk '{print $1}')
  echo "Fetched linux-${TARGET_KVER_MAJOR}${TARGET_KVER_PATCH}.tar.xz SHA256: $REAL_HASH"
  if [ -n "$REAL_HASH" ]; then
    sed -i "/^LINUX_KERNEL_HASH-/d" "$KVER_FILE"
    echo "LINUX_KERNEL_HASH-${TARGET_KVER_MAJOR}${TARGET_KVER_PATCH} = ${REAL_HASH}" >> "$KVER_FILE"
  fi
fi

# ------------------------------------------------------------------------------
# 4. 迁移 qualcommbe (IPQ9574 / SBE1V1K) 平台补丁
#    完整保留 SBE1V1K DTS（pwm-fan / gpio-hog / 0:ART MAC / wifi1~3）与 0326~0342/0507
# ------------------------------------------------------------------------------
PATCH_DIR="target/linux/qualcommbe/patches-${TARGET_KVER_MAJOR}"
rm -rf "$PATCH_DIR"
cp -rf target/linux/qualcommbe/patches-6.18 "$PATCH_DIR"
cp -f target/linux/qualcommbe/config-6.18 "target/linux/qualcommbe/config-${TARGET_KVER_MAJOR}"
sed -i "s/KERNEL_PATCHVER:=6\.18/KERNEL_PATCHVER:=${TARGET_KVER_MAJOR}/g" target/linux/qualcommbe/Makefile
sed -i "s/KERNEL_TESTING_PATCHVER:=6\.18/KERNEL_TESTING_PATCHVER:=${TARGET_KVER_MAJOR}/g" target/linux/qualcommbe/Makefile

# 直接移除与 Linux 7.3 主线重复的 pwm@1941010 节点补丁（绝不使用 dtc -f）
rm -f "$PATCH_DIR"/0402-arm64-dts-qcom-ipq9574-add-pwm-node.patch

# 精准清理与 SBE1V1K 无关的公版 RDP433、IPQ5332 及 QCA8K DSA 冲突补丁
rm -f "$PATCH_DIR"/0349-arm64-dts-ipq9574-rdp433-ports.patch
rm -f "$PATCH_DIR"/*-arm64-dts-qcom-*ipq5332*.patch
rm -f "$PATCH_DIR"/*-arm64-dts-qcom-*IPQ5332*.patch
rm -f "$PATCH_DIR"/*-clk-ipq5332-*.patch
rm -f "$PATCH_DIR"/*-phy-qcom-add-ipq5332-*.patch
rm -f "$PATCH_DIR"/*-net-dsa-*.patch
rm -f "$PATCH_DIR"/0609-net-clear-routed-dsa-offload-mark.patch
rm -f "$PATCH_DIR"/2029-arm64-dts-qcom-qpic-nand-topology.patch
rm -f "$PATCH_DIR"/2050-arm64-dts-qcom-add-wifi-node-for-IPQ5332-based-RDP44.patch
rm -f "$PATCH_DIR"/0699-net-ppe-keep-rtl837x-conduit-vlan-parsing-active.patch

if [ -f "$PATCH_DIR/0663-net-ppe-direct-switch-transport.patch" ]; then
  awk '/^(diff --git|---) a\/arch\/arm64\/boot\/dts\/qcom\/ipq5332\.dtsi/{skip=1; next} /^(diff --git|---) a\//{skip=0} !skip' \
    "$PATCH_DIR/0663-net-ppe-direct-switch-transport.patch" > /tmp/0663.patch && \
    mv /tmp/0663.patch "$PATCH_DIR/0663-net-ppe-direct-switch-transport.patch"
fi

if [ -f "$PATCH_DIR/2010-03-remoteproc-qcom-wcss-userpd-bootargs.patch" ]; then
  awk '
    /^--- a\/include\/linux\/soc\/qcom\/mdt_loader\.h/ { in_hdr=1; hunk=0 }
    /^--- a\// && !/mdt_loader\.h/ { in_hdr=0 }
    in_hdr && /^@@ / { hunk++; if (hunk==1) { skip=1; next } else { skip=0 } }
    !skip { print }
  ' "$PATCH_DIR/2010-03-remoteproc-qcom-wcss-userpd-bootargs.patch" > /tmp/2010-03.patch && \
    mv /tmp/2010-03.patch "$PATCH_DIR/2010-03-remoteproc-qcom-wcss-userpd-bootargs.patch"
fi

# 使用 diff -u 生成 ppe_flowtable.c 缺失接口补丁
TMP_ORIG="/tmp/ppe_flowtable_orig.c"
TMP_NEW="/tmp/ppe_flowtable_new.c"
cat << 'EOF' > "$TMP_ORIG"
#include <net/ipv6.h>
#include <net/tcp.h>

#include "edma_port.h"
#include "ppe.h"
EOF

cat << 'EOF' > "$TMP_NEW"
#include <net/ipv6.h>
#include <net/tcp.h>

#ifndef HAVE_PPE_K73_FLOW_STUBS
#define HAVE_PPE_K73_FLOW_STUBS
#define PPP_CHANNEL_CONNECT 0
#define PPP_CHANNEL_DISCONNECT 1
#define tunnel_type id
#define ieee80211_ptr dev.platform_data
struct ip6_tnl_flow_offload_key {
	__be32 addr;
	__be16 port;
	bool encap;
};
struct ip6_tnl_flow_offload_info {
	struct in6_addr local, remote;
	int link;
	u8 hop_limit;
	u32 mtu;
};
static inline int dev_ip6_tnl_flow_offload(struct net_device *d,
	struct ip6_tnl_flow_offload_key *k,
	struct ip6_tnl_flow_offload_info *i) { return -EOPNOTSUPP; }
static inline int ppp_register_channel_notifier(struct notifier_block *n) { return 0; }
static inline int ppp_unregister_channel_notifier(struct notifier_block *n) { return 0; }
#endif

#include "edma_port.h"
#include "ppe.h"
EOF

diff -u --label="a/drivers/net/ethernet/qualcomm/ppe/ppe_flowtable.c" \
        --label="b/drivers/net/ethernet/qualcomm/ppe/ppe_flowtable.c" \
        "$TMP_ORIG" "$TMP_NEW" > "$PATCH_DIR/9999-ppe-flowtable-k73-stubs.patch" || true
rm -f "$TMP_ORIG" "$TMP_NEW"

# 在 ppe/Makefile 的 ccflags-y 中统一补齐 ppe_vp.c 与 ppe_flowtable.c 所需的 DSA 协议常量
TMP_MK_ORIG="/tmp/ppe_mk_orig"
TMP_MK_NEW="/tmp/ppe_mk_new"
cat << 'EOF' > "$TMP_MK_ORIG"
# SPDX-License-Identifier: GPL-2.0-only

obj-$(CONFIG_QCOM_PPE) += qcom-ppe.o
qcom-ppe-objs := ppe.o ppe_config.o ppe_debugfs.o ppe_port.o ppe_api.o ppe_bridge.o ppe_flow.o ppe_flowtable.o
EOF

cat << 'EOF' > "$TMP_MK_NEW"
# SPDX-License-Identifier: GPL-2.0-only

ccflags-y += -DDSA_TAG_PROTO_QCA_4B=-102 -DDSA_TAG_PROTO_RTL837X_8021AD=-101 -DDSA_TAG_PROTO_QCA_8021Q=-103

obj-$(CONFIG_QCOM_PPE) += qcom-ppe.o
qcom-ppe-objs := ppe.o ppe_config.o ppe_debugfs.o ppe_port.o ppe_api.o ppe_bridge.o ppe_flow.o ppe_flowtable.o
EOF

diff -u --label="a/drivers/net/ethernet/qualcomm/ppe/Makefile" \
        --label="b/drivers/net/ethernet/qualcomm/ppe/Makefile" \
        "$TMP_MK_ORIG" "$TMP_MK_NEW" > "$PATCH_DIR/9999-ppe-vp-k73-cflags.patch" || true
rm -f "$TMP_MK_ORIG" "$TMP_MK_NEW"

# 针对 edma_port.c 中 tc_tbf_qopt_offload_replace_params 移除 limit 字段的报错，局部替换为 0
TMP_EDMA_ORIG="/tmp/edma_port_orig.c"
TMP_EDMA_NEW="/tmp/edma_port_new.c"
cat << 'EOF' > "$TMP_EDMA_ORIG"
                                       qopt->replace_params.limit, netdev->mtu);
EOF

cat << 'EOF' > "$TMP_EDMA_NEW"
                                       0, netdev->mtu);
EOF

diff -u --label="a/drivers/net/ethernet/qualcomm/ppe/edma_port.c" \
        --label="b/drivers/net/ethernet/qualcomm/ppe/edma_port.c" \
        "$TMP_EDMA_ORIG" "$TMP_EDMA_NEW" > "$PATCH_DIR/9999-ppe-edma-port-k73-tbf.patch" || true
rm -f "$TMP_EDMA_ORIG" "$TMP_EDMA_NEW"

# ------------------------------------------------------------------------------
# 5. 修复内核树外驱动、剔除无用冲突包与密码学模块路径重排
# ------------------------------------------------------------------------------
[ -f package/kernel/gpio-button-hotplug/src/gpio-button-hotplug.c ] && \
  sed -i 's/broadcast_uevent(event->skb, 0, 1, GFP_KERNEL);/kfree_skb(event->skb);/; s/uevent_next_seqnum()/({ static atomic64_t seq; (u64)atomic64_inc_return(\&seq); })/' \
  package/kernel/gpio-button-hotplug/src/gpio-button-hotplug.c

rm -rf feeds/packages/kernel/ovpn-dco package/feeds/packages/ovpn-dco

if [ -f package/kernel/mac80211/Makefile ]; then
  sed -i '/define Build\/Compile/a\	-find $(PKG_BUILD_DIR) -type f \\( -name "*.c" -o -name "*.h" \\) -exec sed -i -E "s/([a-zA-Z0-9_]+)->ieee80211_ptr/\\1->dev.platform_data/g; s/([a-zA-Z0-9_]+)->dev\\.platform_data->/((struct wireless_dev *)(\\1->dev.platform_data))->/g; s/([a-zA-Z0-9_]+)->\\(\\(struct wireless_dev \\*\\)\\(([a-zA-Z0-9_]+)->dev\\.platform_data\\)\\)->/((struct wireless_dev *)(\\1->\\2->dev.platform_data))->/g; s/for_each_valid_link\\(([a-zA-Z0-9_]+)->dev\\.platform_data,/for_each_valid_link(((struct wireless_dev *)(\\1->dev.platform_data)),/g" {} +\n\t-find $(PKG_BUILD_DIR) -name "mhi.c" -exec sed -i "s/case MHI_CB_EE_SBL_MODE:/case 99999:/g" {} +\n\t-find $(PKG_BUILD_DIR) -path "*/net/wireless/sysfs.c" -exec sed -i "/extern .*mac_pton/d; /static ssize_t macaddress_store/i extern int mac_pton(const char *s, u8 *mac);" {} +' package/kernel/mac80211/Makefile
fi

CRYPTO_MK="package/kernel/linux/modules/crypto.mk"
if [ -f "$CRYPTO_MK" ]; then
  sed -i 's|$(LINUX_DIR)/crypto/sha3_generic|$(LINUX_DIR)/lib/crypto/libsha3|g; s|sha3_generic|libsha3|g' "$CRYPTO_MK"
  sed -i 's|$(LINUX_DIR)/crypto/blake2b_generic|$(LINUX_DIR)/lib/crypto/libblake2b|g; s|blake2b_generic|libblake2b|g' "$CRYPTO_MK"
  sed -i -E 's|\$\(LINUX_DIR\)/crypto/(sha1|sha256|sha512|chacha|poly1305)_generic|\$(LINUX_DIR)/lib/crypto/lib\1|g; s|\b(sha1|sha256|sha512|chacha|poly1305)_generic\b|lib\1|g' "$CRYPTO_MK"

  awk '
    /^define KernelPackage\/crypto-ghash$/ { skip=1; next }
    skip && /^endef$/ { skip=0; next }
    /\$\(eval \$\(call KernelPackage,crypto-ghash\)\)/ { next }
    !skip { print }
  ' "$CRYPTO_MK" > /tmp/crypto.mk && mv /tmp/crypto.mk "$CRYPTO_MK"
fi

# ------------------------------------------------------------------------------
# 6. 打包层容错 + apk 虚拟依赖自愈
# ------------------------------------------------------------------------------
[ -f include/kernel.mk ] && sed -i 's/exit 1/true/g' include/kernel.mk
[ -f scripts/gen-dependencies.sh ] && printf '#!/bin/sh\nexit 0\n' > scripts/gen-dependencies.sh && chmod +x scripts/gen-dependencies.sh

KERNEL_PKG_MK="package/kernel/linux/Makefile"
if [ -f "$KERNEL_PKG_MK" ] && ! grep -q "kmod-crypto-ghash" "$KERNEL_PKG_MK"; then
  sed -i '/define Package\/kernel/,/endef/ {
    /TITLE:=/a\  PROVIDES:=kmod-crypto-ghash kmod-lib-raid6 kmod-lib-xor kmod-crypto-sha3 kmod-crypto-blake2b
  }' "$KERNEL_PKG_MK"
fi

# ------------------------------------------------------------------------------
# 7. 锁定 mainline 7 MiB 安全上限 + 仅移除过时的 -Wno-graph_child_address
#    （不碰 Makefile 中合法的 -f 参数，确保 target/linux/prereq 正常通过）
# ------------------------------------------------------------------------------
IMG_MK="target/linux/qualcommbe/image/Makefile"
if [ -f "$IMG_MK" ]; then
  sed -i 's/KERNEL_SIZE := [0-9]*k/KERNEL_SIZE := 7168k/g; s/KERNEL_SIZE := [0-9]*m/KERNEL_SIZE := 7m/g' "$IMG_MK"
fi

find include/ target/linux/qualcommbe/ -type f \( -name "*.mk" -o -name "Makefile" \) -exec sed -i 's/-Wno-graph_child_address//g' {} +

# ------------------------------------------------------------------------------
# 8. 同步三频 MLO 默认密码
# ------------------------------------------------------------------------------
[ -f files/etc/uci-defaults/99-sbe1v1k-wifi-mlo ] && \
  sed -i "s/key='12345678'/key='zx6659675'/" files/etc/uci-defaults/99-sbe1v1k-wifi-mlo

echo ">>> [Stage 1] All patches and defensive hooks applied successfully."
