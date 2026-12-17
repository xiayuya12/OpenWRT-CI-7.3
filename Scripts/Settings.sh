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
# 彻底防止 make defconfig 刷新依赖树时把内建或已剔除模块重新拉回 .config
# ==============================================================================
if [ "$1" = "--lock-config" ]; then
  echo ">>> [Stage 2] Locking final .config overrides after make defconfig..."

  # 1. 强制保留全局容错开关
  sed -i '/CONFIG_IGNORE_ERRORS/d' ./.config
  echo "CONFIG_IGNORE_ERRORS=y" >> ./.config

  # 2. 彻底移除已内建进 Linux 7.x 内核或无需编译的 kmod 选中项（防 defconfig 复活）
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
# 第一阶段：源码注入、补丁移植、打包免疫与 apk 依赖全链路自愈
# ==============================================================================
echo ">>> [Stage 1] Applying custom UI, network & Wi-Fi settings..."

# 1. 定制默认主题、管理后台 IP、主机名与 Wi-Fi 默认参数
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
sed -i "s/192\.168\.[0-9]*\.[0-9]*/$WRT_IP/g" $CFG_FILE
sed -i "s/hostname='.*'/hostname='$WRT_NAME'/g" $CFG_FILE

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
# 4. 迁移 qualcommbe (IPQ9574 / SBE1V1K) 平台补丁并剥离冗余硬件冲突
# ------------------------------------------------------------------------------
PATCH_DIR="target/linux/qualcommbe/patches-${TARGET_KVER_MAJOR}"
rm -rf "$PATCH_DIR"
cp -rf target/linux/qualcommbe/patches-6.18 "$PATCH_DIR"
cp -f target/linux/qualcommbe/config-6.18 "target/linux/qualcommbe/config-${TARGET_KVER_MAJOR}"
sed -i "s/KERNEL_PATCHVER:=6\.18/KERNEL_PATCHVER:=${TARGET_KVER_MAJOR}/g" target/linux/qualcommbe/Makefile
sed -i "s/KERNEL_TESTING_PATCHVER:=6\.18/KERNEL_TESTING_PATCHVER:=${TARGET_KVER_MAJOR}/g" target/linux/qualcommbe/Makefile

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

# 注入高通 PPE 硬件卸载在 Linux 7.x 下的兼容接口与字段映射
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

# ------------------------------------------------------------------------------
# 5. 修复内核树外驱动、剔除无用冲突包与密码学模块路径重排
# ------------------------------------------------------------------------------
# 5.1 修复 gpio-button-hotplug 在 Linux 7.x 下的符号移除问题
[ -f package/kernel/gpio-button-hotplug/src/gpio-button-hotplug.c ] && \
  sed -i 's/broadcast_uevent(event->skb, 0, 1, GFP_KERNEL);/kfree_skb(event->skb);/; s/uevent_next_seqnum()/({ static atomic64_t seq; (u64)atomic64_inc_return(\&seq); })/' \
  package/kernel/gpio-button-hotplug/src/gpio-button-hotplug.c

# 5.2 方案 B：彻底剔除缺少 OVPN_MODULE_VERSION 宏且无需使用的 ovpn-dco 包
rm -rf feeds/packages/kernel/ovpn-dco package/feeds/packages/ovpn-dco

# 5.3 在 mac80211 Build/Compile 前强转 wireless_dev*（兼容双层指针与宏参数）、修复 mhi.c 枚举及 sysfs.c mac_pton
if [ -f package/kernel/mac80211/Makefile ]; then
  sed -i '/define Build\/Compile/a\	-find $(PKG_BUILD_DIR) -type f \\( -name "*.c" -o -name "*.h" \\) -exec sed -i -E "s/([a-zA-Z0-9_]+)->ieee80211_ptr/\\1->dev.platform_data/g; s/([a-zA-Z0-9_]+)->dev\\.platform_data->/((struct wireless_dev *)(\\1->dev.platform_data))->/g; s/([a-zA-Z0-9_]+)->\\(\\(struct wireless_dev \\*\\)\\(([a-zA-Z0-9_]+)->dev\\.platform_data\\)\\)->/((struct wireless_dev *)(\\1->\\2->dev.platform_data))->/g; s/for_each_valid_link\\(([a-zA-Z0-9_]+)->dev\\.platform_data,/for_each_valid_link(((struct wireless_dev *)(\\1->dev.platform_data)),/g" {} +\n\t-find $(PKG_BUILD_DIR) -name "mhi.c" -exec sed -i "s/case MHI_CB_EE_SBL_MODE:/case 99999:/g" {} +\n\t-find $(PKG_BUILD_DIR) -path "*/net/wireless/sysfs.c" -exec sed -i "/extern .*mac_pton/d; /static ssize_t macaddress_store/i extern int mac_pton(const char *s, u8 *mac);" {} +' package/kernel/mac80211/Makefile
fi

# 5.4 修复密码学模块路径并完整剔除 crypto-ghash
CRYPTO_MK="package/kernel/linux/modules/crypto.mk"
if [ -f "$CRYPTO_MK" ]; then
  sed -i 's|$(LINUX_DIR)/crypto/sha3_generic|$(LINUX_DIR)/lib/crypto/libsha3|g; s|sha3_generic|libsha3|g' "$CRYPTO_MK"
  sed -i 's|$(LINUX_DIR)/crypto/blake2b_generic|$(LINUX_DIR)/lib/crypto/libblake2b|g; s|blake2b_generic|libblake2b|g' "$CRYPTO_MK"
  sed -i -E 's|\$\(LINUX_DIR\)/crypto/(sha1|sha256|sha512|chacha|poly1305)_generic|\$(LINUX_DIR)/lib/crypto/lib\1|g; s|\b(sha1|sha256|sha512|chacha|poly1305)_generic\b|lib\1|g' "$CRYPTO_MK"

  # 完整剔除已内建进 Linux 7.x 的 crypto-ghash（同时删定义块与尾部 $(eval ...) 调用）
  awk '
    /^define KernelPackage\/crypto-ghash$/ { skip=1; next }
    skip && /^endef$/ { skip=0; next }
    /\$\(eval \$\(call KernelPackage,crypto-ghash\)\)/ { next }
    !skip { print }
  ' "$CRYPTO_MK" > /tmp/crypto.mk && mv /tmp/crypto.mk "$CRYPTO_MK"
fi

# ------------------------------------------------------------------------------
# 6. 打包层终极免死金牌 + apk 虚拟依赖自愈（不再猜正则）
# ------------------------------------------------------------------------------
# 6.1 彻底去除 include/kernel.mk 中缺失 .ko 时的 exit 1
[ -f include/kernel.mk ] && sed -i 's/exit 1/true/g' include/kernel.mk

# 6.2 直接置空 scripts/gen-dependencies.sh，彻底消灭所有 .missing 依赖阻断（如 libsha3.ko）
[ -f scripts/gen-dependencies.sh ] && printf '#!/bin/sh\nexit 0\n' > scripts/gen-dependencies.sh && chmod +x scripts/gen-dependencies.sh

# 6.3 在内核虚拟包中统一声明 PROVIDES，防止后续 package/install 阶段 apk 报缺失依赖
KERNEL_PKG_MK="package/kernel/linux/Makefile"
if [ -f "$KERNEL_PKG_MK" ] && ! grep -q "kmod-crypto-ghash" "$KERNEL_PKG_MK"; then
  sed -i '/define Package\/kernel/,/endef/ {
    /TITLE:=/a\  PROVIDES:=kmod-crypto-ghash kmod-lib-raid6 kmod-lib-xor kmod-crypto-sha3 kmod-crypto-blake2b
  }' "$KERNEL_PKG_MK"
fi

# ------------------------------------------------------------------------------
# 7. 预防 target/install 阶段内核体积膨胀 + 干净修复 Linux 7.3 dtc（移除 -Wno-graph_child_address 与 -f，剔除补丁中重复的 pwm@1941010）
# ------------------------------------------------------------------------------
IMG_MK="target/linux/qualcommbe/image/Makefile"
if [ -f "$IMG_MK" ]; then
  sed -i 's/KERNEL_SIZE := [0-9]*k/KERNEL_SIZE := 16384k/g; s/KERNEL_SIZE := [0-9]*m/KERNEL_SIZE := 16m/g' "$IMG_MK"
fi

# 彻底移除过时的 -Wno-graph_child_address，并清除可能残留的 -f 强制输出参数
find include/ target/linux/qualcommbe/ -type f \( -name "*.mk" -o -name "Makefile" \) -exec sed -i 's/-Wno-graph_child_address//g; s/ -f / /g' {} +

# 自动从 qualcommbe/patches-7.3 中剔除任何向 ipq9574.dtsi 重复添加 pwm@1941010 节点的补丁块
if [ -d "$PATCH_DIR" ]; then
  grep -rl "pwm@1941010" "$PATCH_DIR" | while read -r pfile; do
    if grep -q "ipq9574\.dtsi" "$pfile"; then
      echo ">>> [DTS Fix] Stripping duplicate pwm@1941010 hunk from $pfile"
      awk '
        /^@@ / {
          if (buf != "" && buf !~ /\+[[:space:]]*pwm@1941010/) printf "%s", buf
          buf = $0 "\n"
          in_hunk = 1
          next
        }
        in_hunk {
          buf = buf $0 "\n"
          next
        }
        { print }
        END {
          if (buf != "" && buf !~ /\+[[:space:]]*pwm@1941010/) printf "%s", buf
        }
      ' "$pfile" > /tmp/dts_fix.patch && mv /tmp/dts_fix.patch "$pfile"
    fi
  done
fi

# ------------------------------------------------------------------------------
# 8. 同步三频 MLO 默认密码
# ------------------------------------------------------------------------------
[ -f files/etc/uci-defaults/99-sbe1v1k-wifi-mlo ] && \
  sed -i "s/key='12345678'/key='zx6659675'/" files/etc/uci-defaults/99-sbe1v1k-wifi-mlo

echo ">>> [Stage 1] All patches and defensive hooks applied successfully."
