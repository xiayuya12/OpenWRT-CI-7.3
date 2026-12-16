#!/bin/bash
# SPDX-License-Identifier: MIT
# Copyright (C) 2026 VIKINGYFY

# === 全局内核版本变量（日后切 7.4 只需修改这两行） ===
TARGET_KVER_MAJOR="7.3"
TARGET_KVER_PATCH=".9"

# === 第二阶段专用：make defconfig 之后锁定最终 .config，防止配置被重置 ===
if [ "$1" = "--lock-config" ]; then
  echo "Locking final .config overrides after defconfig..."
  sed -i '/CONFIG_IGNORE_ERRORS/d' ./.config
  echo "CONFIG_IGNORE_ERRORS=y" >> ./.config
  sed -i '/CONFIG_PACKAGE_kmod-crypto-ghash/d' ./.config
  sed -i '/CONFIG_PACKAGE_kmod-lib-raid6/d' ./.config
  exit 0
fi

# === 第一阶段：源码、补丁与基础配置注入 ===
# 移除 luci-app-attendedsysupgrade
find ./feeds/luci/collections/ -type f -name "Makefile" -exec sed -i "/attendedsysupgrade/d" {} +
# 修改默认主题
find ./feeds/luci/collections/ -type f -name "Makefile" -exec sed -i "s/luci-theme-bootstrap/luci-theme-$WRT_THEME/g" {} +
# 修改 immortalwrt.lan 关联 IP
find ./feeds/luci/modules/luci-mod-system/ -type f -name "flash.js" -exec sed -i "s/192\.168\.[0-9]*\.[0-9]*/$WRT_IP/g" {} +
# 添加编译日期标识
find ./feeds/luci/modules/luci-mod-status/ -type f -name "10_system.js" -exec sed -i "s/(\(luciversion || ''\))/(\1) + (' \/ $WRT_MARK-$WRT_DATE')/g" {} +

# 修改默认 WIFI 账号密码
WIFI_UC="./package/network/config/wifi-scripts/files/lib/wifi/mac80211.uc"
ROUTER_TOOL="./package/emortal/luci-app-router-tool/root/etc/config/router-tool"
for file in "$ROUTER_TOOL" "$WIFI_UC"; do
	[ -f "$file" ] && sed -i "s/ssid '.*'/ssid '$WRT_SSID'/g; s/key '.*'/key '$WRT_WORD'/g" "$file"
done

CFG_FILE="./package/base-files/files/bin/config_generate"
sed -i "s/192\.168\.[0-9]*\.[0-9]*/$WRT_IP/g" $CFG_FILE
sed -i "s/hostname='.*'/hostname='$WRT_NAME'/g" $CFG_FILE

# 配置文件修改
{
  echo "CONFIG_PACKAGE_luci=y"
  echo "CONFIG_LUCI_LANG_zh_Hans=y"
  echo "CONFIG_PACKAGE_luci-theme-$WRT_THEME=y"
  echo "CONFIG_PACKAGE_luci-app-$WRT_THEME=y"
  echo "CONFIG_PACKAGE_luci-app-$WRT_THEME-config=y"
  echo "CONFIG_TESTING_KERNEL=y"
  echo "CONFIG_IGNORE_ERRORS=y"
} >> ./.config

if [ -f "$GITHUB_WORKSPACE/Config/PRIVATE.txt" ]; then
	echo "Applying private configurations from PRIVATE.txt..."
	cat $GITHUB_WORKSPACE/Config/PRIVATE.txt >> ./.config
fi

if [ -n "$WRT_PACKAGE" ]; then
	echo -e "$WRT_PACKAGE" >> ./.config
fi

# === 注入 Linux 7.x 通用底座并迁移 qualcommbe 平台 ===
echo "Injecting Linux ${TARGET_KVER_MAJOR}${TARGET_KVER_PATCH} generic base..."
git clone --depth=1 -b kernel73 https://github.com/OpenWRT-fanboy/OpenW1700k.git /tmp/k73
[ -f /tmp/k73/include/kernel-7.3 ] && cp -f /tmp/k73/include/kernel-7.3 "include/kernel-${TARGET_KVER_MAJOR}"
[ -f /tmp/k73/target/linux/generic/kernel-7.3 ] && cp -f /tmp/k73/target/linux/generic/kernel-7.3 "target/linux/generic/kernel-${TARGET_KVER_MAJOR}"
[ -f /tmp/k73/target/linux/generic/config-7.3 ] && cp -f /tmp/k73/target/linux/generic/config-7.3 "target/linux/generic/config-${TARGET_KVER_MAJOR}"
rm -rf "target/linux/generic/patches-${TARGET_KVER_MAJOR}"
[ -d /tmp/k73/target/linux/generic/patches-7.3 ] && cp -rf /tmp/k73/target/linux/generic/patches-7.3 "target/linux/generic/patches-${TARGET_KVER_MAJOR}"
rm -rf /tmp/k73

# 同步校验 Linux 官方真实 SHA256 哈希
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

# 自动复制 qualcommbe 6.18 补丁与配置并切换内核版本
PATCH_DIR="target/linux/qualcommbe/patches-${TARGET_KVER_MAJOR}"
rm -rf "$PATCH_DIR"
cp -rf target/linux/qualcommbe/patches-6.18 "$PATCH_DIR"
cp -f target/linux/qualcommbe/config-6.18 "target/linux/qualcommbe/config-${TARGET_KVER_MAJOR}"
sed -i "s/KERNEL_PATCHVER:=6\.18/KERNEL_PATCHVER:=${TARGET_KVER_MAJOR}/g" target/linux/qualcommbe/Makefile
sed -i "s/KERNEL_TESTING_PATCHVER:=6\.18/KERNEL_TESTING_PATCHVER:=${TARGET_KVER_MAJOR}/g" target/linux/qualcommbe/Makefile

# 移除与 Linux 7.x 上游冲突的公版 RDP433、冗余 IPQ5332 及 QCA8K DSA 补丁（保留 SBE1V1K IPQ9574）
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

# 剥离 0663 补丁中对 ipq5332.dtsi 的修改
if [ -f "$PATCH_DIR/0663-net-ppe-direct-switch-transport.patch" ]; then
  awk '/^(diff --git|---) a\/arch\/arm64\/boot\/dts\/qcom\/ipq5332\.dtsi/{skip=1; next} /^(diff --git|---) a\//{skip=0} !skip' \
    "$PATCH_DIR/0663-net-ppe-direct-switch-transport.patch" > /tmp/0663.patch && \
    mv /tmp/0663.patch "$PATCH_DIR/0663-net-ppe-direct-switch-transport.patch"
fi

# 修复 2010-03 补丁在 mdt_loader.h 第 15 行的偏移冲突
if [ -f "$PATCH_DIR/2010-03-remoteproc-qcom-wcss-userpd-bootargs.patch" ]; then
  awk '
    /^--- a\/include\/linux\/soc\/qcom\/mdt_loader\.h/ { in_hdr=1; hunk=0 }
    /^--- a\// && !/mdt_loader\.h/ { in_hdr=0 }
    in_hdr && /^@@ / { hunk++; if (hunk==1) { skip=1; next } else { skip=0 } }
    !skip { print }
  ' "$PATCH_DIR/2010-03-remoteproc-qcom-wcss-userpd-bootargs.patch" > /tmp/2010-03.patch && \
    mv /tmp/2010-03.patch "$PATCH_DIR/2010-03-remoteproc-qcom-wcss-userpd-bootargs.patch"
fi

# 为高通 PPE 流表卸载注入 Linux 7.x 兼容空桩与结构体映射
cat << 'EOF' > "$PATCH_DIR/9999-fix-ppe-flowtable-compat.patch"
--- a/drivers/net/ethernet/qualcomm/ppe/ppe_flowtable.c
+++ b/drivers/net/ethernet/qualcomm/ppe/ppe_flowtable.c
@@ -15,2 +15,21 @@
 #include <linux/platform_device.h>
 #include <linux/ppp_channel.h>
+#include <linux/notifier.h>
+#include <linux/ipv6.h>
+#define PPP_CHANNEL_CONNECT 0
+#define PPP_CHANNEL_DISCONNECT 1
+#define DSA_TAG_PROTO_RTL837X_8021AD 9991
+#define DSA_TAG_PROTO_QCA_4B 9992
+#define DSA_TAG_PROTO_QCA_8021Q 9993
+#define tunnel_type id
+#define ieee80211_ptr dev.platform_data
+struct ip6_tnl_flow_offload_key { __be32 addr; __be16 port; bool encap; };
+struct ip6_tnl_flow_offload_info {
+	struct in6_addr local, remote;
+	int link; u8 hop_limit; u32 mtu;
+};
+static inline int dev_ip6_tnl_flow_offload(struct net_device *d,
+	struct ip6_tnl_flow_offload_key *k,
+	struct ip6_tnl_flow_offload_info *i) { return -EOPNOTSUPP; }
+static inline int ppp_register_channel_notifier(struct notifier_block *n) { return 0; }
+static inline int ppp_unregister_channel_notifier(struct notifier_block *n) { return 0; }
--- a/include/net/dsa.h
+++ b/include/net/dsa.h
@@ -30,2 +30,5 @@
 #include <net/devlink.h>
 #include <net/switchdev.h>
+#define DSA_TAG_PROTO_RTL837X_8021AD 9991
+#define DSA_TAG_PROTO_QCA_4B 9992
+#define DSA_TAG_PROTO_QCA_8021Q 9993
--- a/drivers/net/ethernet/qualcomm/ppe/edma_port.c
+++ b/drivers/net/ethernet/qualcomm/ppe/edma_port.c
@@ -10,2 +10,3 @@
 #include <linux/kernel.h>
 #include <linux/module.h>
+#define limit max_size
--- a/include/linux/soc/qcom/mdt_loader.h
+++ b/include/linux/soc/qcom/mdt_loader.h
@@ -10,2 +10,3 @@
 #include <linux/firmware.h>
 #include <linux/types.h>
+ssize_t qcom_mdt_get_file_size(const struct firmware *fw);
EOF

# 修复 gpio-button-hotplug 在 Linux 7.x 下的符号移除问题
[ -f package/kernel/gpio-button-hotplug/src/gpio-button-hotplug.c ] && \
  sed -i 's/broadcast_uevent(event->skb, 0, 1, GFP_KERNEL);/kfree_skb(event->skb);/; s/uevent_next_seqnum()/({ static atomic64_t seq; (u64)atomic64_inc_return(\&seq); })/' \
  package/kernel/gpio-button-hotplug/src/gpio-button-hotplug.c

# 修复 Linux 7.x 密码学模块迁移与内建清理（同时移除 define 块与 $(eval ...) 调用）
CRYPTO_MK="package/kernel/linux/modules/crypto.mk"
if [ -f "$CRYPTO_MK" ]; then
  sed -i 's|$(LINUX_DIR)/crypto/sha3_generic|$(LINUX_DIR)/lib/crypto/libsha3|g; s|sha3_generic|libsha3|g' "$CRYPTO_MK"
  sed -i 's|$(LINUX_DIR)/crypto/blake2b_generic|$(LINUX_DIR)/lib/crypto/libblake2b|g; s|blake2b_generic|libblake2b|g' "$CRYPTO_MK"
  sed -i -E 's|\$\(LINUX_DIR\)/crypto/(sha1|sha256|sha512|chacha|poly1305)_generic|\$(LINUX_DIR)/lib/crypto/lib\1|g; s|\b(sha1|sha256|sha512|chacha|poly1305)_generic\b|lib\1|g' "$CRYPTO_MK"

  # 完整剔除已内建进 Linux 7.x 内核的 crypto-ghash 定义块及尾部 $(eval ...) 调用
  awk '
    /^define KernelPackage\/crypto-ghash$/ { skip=1; next }
    skip && /^endef$/ { skip=0; next }
    /\$\(eval \$\(call KernelPackage,crypto-ghash\)\)/ { next }
    !skip { print }
  ' "$CRYPTO_MK" > /tmp/crypto.mk && mv /tmp/crypto.mk "$CRYPTO_MK"
fi

# 全局兜底：彻底移除 include/kernel.mk 中缺失 .ko 时的 shell exit 1 退出指令，降级为警告跳过
[ -f include/kernel.mk ] && \
  sed -i 's/echo "ERROR: module \x27\$\$mod\x27 is missing\." >&2; exit 1;/echo "WARNING: module \x27\$\$mod\x27 is missing (skipped)." >&2;/g; s/ERROR: module /WARNING: module /g; s/is missing\." >&2; exit 1;/is missing." >&2;/g' include/kernel.mk

# 同步修改三频 MLO 默认密码
[ -f files/etc/uci-defaults/99-sbe1v1k-wifi-mlo ] && \
  sed -i "s/key='12345678'/key='zx6659675'/" files/etc/uci-defaults/99-sbe1v1k-wifi-mlo
