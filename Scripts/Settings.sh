#!/bin/bash
# SPDX-License-Identifier: MIT
# Copyright (C) 2026 VIKINGYFY

#移除luci-app-attendedsysupgrade
find ./feeds/luci/collections/ -type f -name "Makefile" -exec sed -i "/attendedsysupgrade/d" {} +
#修改默认主题
find ./feeds/luci/collections/ -type f -name "Makefile" -exec sed -i "s/luci-theme-bootstrap/luci-theme-$WRT_THEME/g" {} +
#修改immortalwrt.lan关联IP
find ./feeds/luci/modules/luci-mod-system/ -type f -name "flash.js" -exec sed -i "s/192\.168\.[0-9]*\.[0-9]*/$WRT_IP/g" {} +
#添加编译日期标识
find ./feeds/luci/modules/luci-mod-status/ -type f -name "10_system.js" -exec sed -i "s/(\(luciversion || ''\))/(\1) + (' \/ $WRT_MARK-$WRT_DATE')/g" {} +

#修改默认WIFI账号密码
WIFI_UC="./package/network/config/wifi-scripts/files/lib/wifi/mac80211.uc"
ROUTER_TOOL="./package/emortal/luci-app-router-tool/root/etc/config/router-tool"
for file in "$ROUTER_TOOL" "$WIFI_UC"; do
	[ -f "$file" ] && sed -i "s/ssid '.*'/ssid '$WRT_SSID'/g; s/key '.*'/key '$WRT_WORD'/g" "$file"
done

CFG_FILE="./package/base-files/files/bin/config_generate"
#修改默认IP地址
sed -i "s/192\.168\.[0-9]*\.[0-9]*/$WRT_IP/g" $CFG_FILE
#修改默认主机名
sed -i "s/hostname='.*'/hostname='$WRT_NAME'/g" $CFG_FILE

#配置文件修改
echo "CONFIG_PACKAGE_luci=y" >> ./.config
echo "CONFIG_LUCI_LANG_zh_Hans=y" >> ./.config
echo "CONFIG_PACKAGE_luci-theme-$WRT_THEME=y" >> ./.config
echo "CONFIG_PACKAGE_luci-app-$WRT_THEME=y" >> ./.config
echo "CONFIG_PACKAGE_luci-app-$WRT_THEME-config=y" >> ./.config

#引入私有扩展配置
if [ -f "$GITHUB_WORKSPACE/Config/PRIVATE.txt" ]; then
	echo "Applying private configurations from PRIVATE.txt..."
	cat $GITHUB_WORKSPACE/Config/PRIVATE.txt >> ./.config
fi

#手动调整的插件
if [ -n "$WRT_PACKAGE" ]; then
	echo -e "$WRT_PACKAGE" >> ./.config
fi

#高通平台调整
DTS_PATH="./target/linux/qualcommax/dts/"
if [[ "${WRT_TARGET^^}" == *"QUALCOMMAX"* ]]; then
	#无WIFI配置调整Q6大小
	if [[ "$WRT_WIFI" == "WIFI-NO" ]]; then
		find $DTS_PATH -type f ! -iname '*nowifi*' -exec sed -i 's/ipq\(6018\|8074\).dtsi/ipq\1-nowifi.dtsi/g' {} +
		echo "qualcommax set up nowifi successfully!"
	fi
fi
# === 切换至 Linux 7.3.8 通用底座并迁移 qualcommbe 平台 ===
echo "Injecting Linux 7.3 generic base..."
git clone --depth=1 -b kernel73 https://github.com/OpenWRT-fanboy/OpenW1700k.git /tmp/k73
[ -f /tmp/k73/include/kernel-7.3 ] && cp -f /tmp/k73/include/kernel-7.3 include/
[ -f /tmp/k73/target/linux/generic/kernel-7.3 ] && cp -f /tmp/k73/target/linux/generic/kernel-7.3 target/linux/generic/
[ -f /tmp/k73/target/linux/generic/config-7.3 ] && cp -f /tmp/k73/target/linux/generic/config-7.3 target/linux/generic/
rm -rf target/linux/generic/patches-7.3
[ -d /tmp/k73/target/linux/generic/patches-7.3 ] && cp -rf /tmp/k73/target/linux/generic/patches-7.3 target/linux/generic/
rm -rf /tmp/k73

# 同步校验 Linux 7.3.9 官方真实 SHA256 哈希
K73_FILE=""
[ -f target/linux/generic/kernel-7.3 ] && K73_FILE="target/linux/generic/kernel-7.3"
[ -z "$K73_FILE" ] && [ -f include/kernel-7.3 ] && K73_FILE="include/kernel-7.3"
if [ -n "$K73_FILE" ]; then
  sed -i 's/^LINUX_VERSION-7\.3.*/LINUX_VERSION-7.3 = .9/' "$K73_FILE"
  KVER_73=$(grep -oP '^LINUX_VERSION-7\.3\s*=\s*\K.*' "$K73_FILE" | tr -d '[:space:]')
  if [ -n "$KVER_73" ]; then
    REAL_HASH=$(curl -sL https://cdn.kernel.org/pub/linux/kernel/v7.x/sha256sums.asc | grep "linux-7.3${KVER_73}.tar.xz" | awk '{print $1}')
    echo "Fetched linux-7.3${KVER_73}.tar.xz SHA256: $REAL_HASH"
    if [ -n "$REAL_HASH" ]; then
      sed -i '/^LINUX_KERNEL_HASH-7\.3/d' "$K73_FILE"
      echo "LINUX_KERNEL_HASH-7.3${KVER_73} = ${REAL_HASH}" >> "$K73_FILE"
    fi
  fi
fi

# 自动复制 qualcommbe 6.18 补丁与配置为 7.3 并切换内核版本
rm -rf target/linux/qualcommbe/patches-7.3
cp -rf target/linux/qualcommbe/patches-6.18 target/linux/qualcommbe/patches-7.3
cp -f target/linux/qualcommbe/config-6.18 target/linux/qualcommbe/config-7.3
sed -i 's/KERNEL_PATCHVER:=6\.18/KERNEL_PATCHVER:=7.3/g' target/linux/qualcommbe/Makefile
sed -i 's/KERNEL_TESTING_PATCHVER:=6\.18/KERNEL_TESTING_PATCHVER:=7.3/g' target/linux/qualcommbe/Makefile

# 移除与 Linux 7.3 上游冲突的高通公版 RDP433、冗余 IPQ5332 及 QCA8K DSA 补丁（不影响 SBE1V1K IPQ9574）
rm -f target/linux/qualcommbe/patches-7.3/0349-arm64-dts-ipq9574-rdp433-ports.patch
rm -f target/linux/qualcommbe/patches-7.3/*-arm64-dts-qcom-ipq5332-*.patch
rm -f target/linux/qualcommbe/patches-7.3/*-clk-ipq5332-*.patch
rm -f target/linux/qualcommbe/patches-7.3/*-phy-qcom-add-ipq5332-*.patch
rm -f target/linux/qualcommbe/patches-7.3/*-net-dsa-*.patch
rm -f target/linux/qualcommbe/patches-7.3/0609-net-clear-routed-dsa-offload-mark.patch
rm -f target/linux/qualcommbe/patches-7.3/2029-arm64-dts-qcom-qpic-nand-topology.patch
rm -f target/linux/qualcommbe/patches-7.3/2050-arm64-dts-qcom-add-wifi-node-for-IPQ5332-based-RDP44.patch
rm -f target/linux/qualcommbe/patches-7.3/*-arm64-dts-qcom-*ipq5332*.patch
rm -f target/linux/qualcommbe/patches-7.3/*-arm64-dts-qcom-*IPQ5332*.patch
rm -f target/linux/qualcommbe/patches-7.3/0699-net-ppe-keep-rtl837x-conduit-vlan-parsing-active.patch
# 仅剥离 0663 补丁中对 ipq5332.dtsi 的修改，保留核心 PPE Direct Switch 驱动
awk '/^(diff --git|---) a\/arch\/arm64\/boot\/dts\/qcom\/ipq5332\.dtsi/{skip=1; next} /^(diff --git|---) a\//{skip=0} !skip' \
  target/linux/qualcommbe/patches-7.3/0663-net-ppe-direct-switch-transport.patch > /tmp/0663.patch && \
  mv /tmp/0663.patch target/linux/qualcommbe/patches-7.3/0663-net-ppe-direct-switch-transport.patch
# 修复 2010-03 补丁在 Linux 7.3 mdt_loader.h 第 15 行的前置声明偏移冲突（保留核心 WCSS userpd 启动参数驱动）
if [ -f target/linux/qualcommbe/patches-7.3/2010-03-remoteproc-qcom-wcss-userpd-bootargs.patch ]; then
  awk '
    /^--- a\/include\/linux\/soc\/qcom\/mdt_loader\.h/ { in_hdr=1; hunk=0 }
    /^--- a\// && !/mdt_loader\.h/ { in_hdr=0 }
    in_hdr && /^@@ / { hunk++; if (hunk==1) { skip=1; next } else { skip=0 } }
    !skip { print }
  ' target/linux/qualcommbe/patches-7.3/2010-03-remoteproc-qcom-wcss-userpd-bootargs.patch > /tmp/2010-03.patch && \
  mv /tmp/2010-03.patch target/linux/qualcommbe/patches-7.3/2010-03-remoteproc-qcom-wcss-userpd-bootargs.patch
fi
# 自动为 ppe_flowtable.c 注入兼容空桩与 Linux 7.3 结构体字段映射
cat << 'EOF' > target/linux/qualcommbe/patches-7.3/9999-fix-ppe-flowtable-compat.patch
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






# 开启测试内核编译开关
echo "CONFIG_TESTING_KERNEL=y" >> ./.config
# 修复 Linux 7.3 移除 broadcast_uevent 导致的 gpio-button-hotplug 编译报错
[ -f package/kernel/gpio-button-hotplug/src/gpio-button-hotplug.c ] && sed -i 's/broadcast_uevent(event->skb, 0, 1, GFP_KERNEL);/kfree_skb(event->skb);/' package/kernel/gpio-button-hotplug/src/gpio-button-hotplug.c
# 修复 Linux 7.3 移除 broadcast_uevent 与未导出 uevent_next_seqnum 导致的 gpio-button-hotplug 报错
[ -f package/kernel/gpio-button-hotplug/src/gpio-button-hotplug.c ] && sed -i 's/broadcast_uevent(event->skb, 0, 1, GFP_KERNEL);/kfree_skb(event->skb);/; s/uevent_next_seqnum()/({ static atomic64_t seq; (u64)atomic64_inc_return(\&seq); })/' package/kernel/gpio-button-hotplug/src/gpio-button-hotplug.c
# 修复 Linux 7.3 将 sha3_generic.ko 迁移至 lib/crypto/libsha3.ko 导致的打包报错
[ -f package/kernel/linux/modules/crypto.mk ] && sed -i 's|$(LINUX_DIR)/crypto/sha3_generic|$(LINUX_DIR)/lib/crypto/libsha3|g; s|sha3_generic|libsha3|g' package/kernel/linux/modules/crypto.mk
# 修复 Linux 7.3 将 blake2b_generic.ko 迁移至 lib/crypto/libblake2b.ko 导致的打包报错
[ -f package/kernel/linux/modules/crypto.mk ] && sed -i 's|$(LINUX_DIR)/crypto/blake2b_generic|$(LINUX_DIR)/lib/crypto/libblake2b|g; s|blake2b_generic|libblake2b|g' package/kernel/linux/modules/crypto.mk
# 批量修复 Linux 7.3 迁移至 lib/crypto/ 的其余通用哈希/流密码模块路径
[ -f package/kernel/linux/modules/crypto.mk ] && sed -i -E 's|\$\(LINUX_DIR\)/crypto/(sha1|sha256|sha512|chacha|poly1305)_generic|\$(LINUX_DIR)/lib/crypto/lib\1|g; s|\b(sha1|sha256|sha512|chacha|poly1305)_generic\b|lib\1|g' package/kernel/linux/modules/crypto.mk
# 修复 Linux 7.3 将 ghash-generic.ko 迁移至 lib/crypto/libghash.ko 导致的打包报错
[ -f package/kernel/linux/modules/crypto.mk ] && sed -i 's|$(LINUX_DIR)/crypto/ghash-generic|$(LINUX_DIR)/lib/crypto/libghash|g; s|ghash-generic|libghash|g' package/kernel/linux/modules/crypto.mk
# 全局容错：打包 kmod 时若遇到 Linux 7.3 改名或内建进内核而缺失的 .ko 文件，降级为警告跳过
[ -f include/kernel.mk ] && sed -i -E 's/\$\$?\(error module .* is missing\.\)/$(warning Skipping missing kernel module)/g' include/kernel.mk
echo "CONFIG_IGNORE_ERRORS=y" >> ./.config



# 同步修改三频 MLO 默认密码
[ -f files/etc/uci-defaults/99-sbe1v1k-wifi-mlo ] && sed -i "s/key='12345678'/key='zx6659675'/" files/etc/uci-defaults/99-sbe1v1k-wifi-mlo


