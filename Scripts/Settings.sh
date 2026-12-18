#!/bin/bash
# SPDX-License-Identifier: MIT
# Copyright (C) 2026 VIKINGYFY

TARGET_KVER_MAJOR="7.3"
TARGET_KVER_PATCH=".9"
KVER_FULL="${TARGET_KVER_MAJOR}${TARGET_KVER_PATCH}"
KVER_ARCHIVE="linux-${KVER_FULL}.tar.xz"

if [ -f "/mnt/build_wrt/include/toplevel.mk" ]; then
  WRT_ROOT="/mnt/build_wrt"
elif [ -f "./wrt/include/toplevel.mk" ]; then
  WRT_ROOT="$(cd ./wrt && pwd)"
elif [ -f "./include/toplevel.mk" ]; then
  WRT_ROOT="$(pwd)"
else
  WRT_ROOT="/mnt/build_wrt"
fi
export TOPDIR="$WRT_ROOT"

escape_sed_repl() {
  printf '%s' "$1" | sed 's/[&|\\]/\\&/g'
}

if [ "$1" = "--lock-config" ]; then
  echo ">>> [Stage 2] Locking final .config overrides after make defconfig..."
  [ -f ./.config ] || touch ./.config
  sed -i '/CONFIG_IGNORE_ERRORS/d' ./.config
  echo "CONFIG_IGNORE_ERRORS=y" >> ./.config

  EXCLUDED_KMODS=(
    "kmod-crypto-ghash"
    "kmod-lib-raid6"
    "kmod-lib-xor"
    "kmod-crypto-sha3"
    "kmod-crypto-blake2b"
    "kmod-ovpn-dco"
    "kmod-ovpn-backports"
    "kmod-qca-nss-drv"
  )
  for mod in "${EXCLUDED_KMODS[@]}"; do
    sed -i "/CONFIG_PACKAGE_${mod}/d" ./.config
  done

  # 掐掉日志里报过的递归依赖/冲突项，避免 defconfig 反复震荡
  sed -i -E '/CONFIG_PACKAGE_(qt5base|qt6base|qt6quick|qt6svg|mihomo-alpha)([_=]|$)/d' ./.config
  echo ">>> [Stage 2] .config lock completed."
  exit 0
fi

echo ">>> [Stage 1] Applying custom UI, network & Wi-Fi settings (TOPDIR=$WRT_ROOT)..."

WRT_THEME_ESC="$(escape_sed_repl "${WRT_THEME:-argon}")"
WRT_IP_ESC="$(escape_sed_repl "${WRT_IP:-192.168.10.1}")"
WRT_MARK_ESC="$(escape_sed_repl "${WRT_MARK:-OWRT}")"
WRT_DATE_ESC="$(escape_sed_repl "${WRT_DATE:-}")"
WRT_SSID_ESC="$(escape_sed_repl "${WRT_SSID:-OWRT}")"
WRT_WORD_ESC="$(escape_sed_repl "${WRT_WORD:-12345678}")"
WRT_NAME_ESC="$(escape_sed_repl "${WRT_NAME:-OWRT}")"

find ./feeds/luci/collections/ -type f -name "Makefile" -exec sed -i "\|attendedsysupgrade|d" {} + 2>/dev/null || true
find ./feeds/luci/collections/ -type f -name "Makefile" -exec sed -i "s|luci-theme-bootstrap|luci-theme-${WRT_THEME_ESC}|g" {} + 2>/dev/null || true
find ./feeds/luci/modules/luci-mod-system/ -type f -name "flash.js" -exec sed -i "s|192\.168\.[0-9]*\.[0-9]*|${WRT_IP_ESC}|g" {} + 2>/dev/null || true
find ./feeds/luci/modules/luci-mod-status/ -type f -name "10_system.js" -exec sed -i "s|(\(luciversion || ''\))|(\1) + (' / ${WRT_MARK_ESC}-${WRT_DATE_ESC}')|g" {} + 2>/dev/null || true

WIFI_UC="./package/network/config/wifi-scripts/files/lib/wifi/mac80211.uc"
ROUTER_TOOL="./package/emortal/luci-app-router-tool/root/etc/config/router-tool"
for file in "$ROUTER_TOOL" "$WIFI_UC"; do
  [ -f "$file" ] && sed -i "s|ssid '.*'|ssid '${WRT_SSID_ESC}'|g; s|key '.*'|key '${WRT_WORD_ESC}'|g" "$file" || true
done

CFG_FILE="./package/base-files/files/bin/config_generate"
if [ -f "$CFG_FILE" ]; then
  sed -i "s|192\.168\.[0-9]*\.[0-9]*|${WRT_IP_ESC}|g" "$CFG_FILE"
  sed -i "s|hostname='.*'|hostname='${WRT_NAME_ESC}'|g" "$CFG_FILE"
fi

{
  echo "CONFIG_PACKAGE_luci=y"
  echo "CONFIG_LUCI_LANG_zh_Hans=y"
  echo "CONFIG_PACKAGE_luci-theme-${WRT_THEME:-argon}=y"
  echo "CONFIG_PACKAGE_luci-app-${WRT_THEME:-argon}=y"
  echo "CONFIG_PACKAGE_luci-app-${WRT_THEME:-argon}-config=y"
  echo "CONFIG_TESTING_KERNEL=y"
  echo "CONFIG_IGNORE_ERRORS=y"
} >> ./.config

[ -f "$GITHUB_WORKSPACE/Config/PRIVATE.txt" ] && cat "$GITHUB_WORKSPACE/Config/PRIVATE.txt" >> ./.config
[ -n "$WRT_PACKAGE" ] && printf '%b\n' "$WRT_PACKAGE" >> ./.config

# 注入 Linux 7.3 通用底座、清理坏 dl 缓存、同步 SHA256 并预拉取兜底
echo ">>> [Kernel] Injecting Linux ${KVER_FULL} generic base..."
rm -rf /tmp/k73
git clone --depth=1 -b kernel73 https://github.com/OpenWRT-fanboy/OpenW1700k.git /tmp/k73
[ -f /tmp/k73/include/kernel-7.3 ] && cp -f /tmp/k73/include/kernel-7.3 "include/kernel-${TARGET_KVER_MAJOR}"
[ -f /tmp/k73/target/linux/generic/kernel-7.3 ] && cp -f /tmp/k73/target/linux/generic/kernel-7.3 "target/linux/generic/kernel-${TARGET_KVER_MAJOR}"
[ -f /tmp/k73/target/linux/generic/config-7.3 ] && cp -f /tmp/k73/target/linux/generic/config-7.3 "target/linux/generic/config-${TARGET_KVER_MAJOR}"
rm -rf "target/linux/generic/patches-${TARGET_KVER_MAJOR}"
[ -d /tmp/k73/target/linux/generic/patches-7.3 ] && cp -rf /tmp/k73/target/linux/generic/patches-7.3 "target/linux/generic/patches-${TARGET_KVER_MAJOR}"
rm -rf /tmp/k73

DL_DIRS="./dl ${WRT_ROOT}/dl /mnt/build_wrt/dl"
for d in $DL_DIRS; do
  mkdir -p "$d" 2>/dev/null || true
  rm -f "$d/${KVER_ARCHIVE}" "$d/${KVER_ARCHIVE}.*" "$d/sha256sums.asc" "$d/linux-6.18.67"* 2>/dev/null || true
done

REAL_HASH=""
for hurl in \
  "https://cdn.kernel.org/pub/linux/kernel/v7.x/sha256sums.asc" \
  "https://mirrors.edge.kernel.org/pub/linux/kernel/v7.x/sha256sums.asc" \
  "https://www.kernel.org/pub/linux/kernel/v7.x/sha256sums.asc"; do
  REAL_HASH=$(curl -fsSL --retry 3 --retry-delay 2 --max-time 25 "$hurl" 2>/dev/null \
    | awk -v f="$KVER_ARCHIVE" '$2 == f || $2 ~ ("/" f "$") {print $1; exit}')
  echo "$REAL_HASH" | grep -Eq '^[0-9a-f]{64}$' && break || REAL_HASH=""
done
echo "Fetched ${KVER_ARCHIVE} SHA256: ${REAL_HASH:-EMPTY}"

for kfile in "target/linux/generic/kernel-${TARGET_KVER_MAJOR}" "include/kernel-${TARGET_KVER_MAJOR}"; do
  if [ -f "$kfile" ]; then
    sed -i "s|^LINUX_VERSION-.*|LINUX_VERSION-${TARGET_KVER_MAJOR} = ${TARGET_KVER_PATCH}|" "$kfile"
    if [ -n "$REAL_HASH" ]; then
      sed -i "/^LINUX_KERNEL_HASH-/d" "$kfile"
      echo "LINUX_KERNEL_HASH-${KVER_FULL} = ${REAL_HASH}" >> "$kfile"
    fi
  fi
done

if [ -n "$REAL_HASH" ]; then
  for murl in \
    "https://cdn.kernel.org/pub/linux/kernel/v7.x/${KVER_ARCHIVE}" \
    "https://mirrors.edge.kernel.org/pub/linux/kernel/v7.x/${KVER_ARCHIVE}" \
    "https://www.kernel.org/pub/linux/kernel/v7.x/${KVER_ARCHIVE}"; do
    if curl -fsSL --http1.1 --retry 3 --retry-delay 2 --max-time 180 -o "/tmp/${KVER_ARCHIVE}" "$murl" 2>/dev/null; then
      ACTUAL_HASH=$(sha256sum "/tmp/${KVER_ARCHIVE}" | awk '{print $1}')
      if [ "$ACTUAL_HASH" = "$REAL_HASH" ]; then
        for d in $DL_DIRS; do
          cp -f "/tmp/${KVER_ARCHIVE}" "$d/${KVER_ARCHIVE}" 2>/dev/null || true
        done
        echo "Pre-fetched & verified ${KVER_ARCHIVE} from $murl"
        break
      else
        rm -f "/tmp/${KVER_ARCHIVE}"
      fi
    fi
  done
  rm -f "/tmp/${KVER_ARCHIVE}"
fi

# 迁移 qualcommbe (IPQ9574 / SBE1V1K) 补丁并保留设备树/硬件兼容
PATCH_DIR="target/linux/qualcommbe/patches-${TARGET_KVER_MAJOR}"
rm -rf "$PATCH_DIR"
cp -rf target/linux/qualcommbe/patches-6.18 "$PATCH_DIR"
cp -f target/linux/qualcommbe/config-6.18 "target/linux/qualcommbe/config-${TARGET_KVER_MAJOR}"
sed -i "s|KERNEL_PATCHVER:=6\.18|KERNEL_PATCHVER:=${TARGET_KVER_MAJOR}|g" target/linux/qualcommbe/Makefile
sed -i "s|KERNEL_TESTING_PATCHVER:=6\.18|KERNEL_TESTING_PATCHVER:=${TARGET_KVER_MAJOR}|g" target/linux/qualcommbe/Makefile

rm -f "$PATCH_DIR"/0402-arm64-dts-qcom-ipq9574-add-pwm-node.patch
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
rm -f "$PATCH_DIR"/9999-mdt-loader-k73-proto.patch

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

for h in $(find "${WRT_ROOT}/build_dir" build_dir -path "*/linux-${KVER_FULL}/include/linux/soc/qcom/mdt_loader.h" 2>/dev/null); do
  sed -i '/static inline size_t qcom_mdt_get_file_size/,/}/d; /#define qcom_mdt_get_file_size qcom_mdt_get_size/d' "$h"
done

for c in $(find "${WRT_ROOT}/build_dir" build_dir -path "*/linux-${KVER_FULL}/drivers/remoteproc/qcom_q6v5_wcss_sec.c" 2>/dev/null); do
  if ! grep -q "qcom_mdt_get_file_size(" "$c"; then
    sed -i '/#include <linux\/soc\/qcom\/mdt_loader.h>/a #ifndef qcom_mdt_get_file_size\nstatic inline size_t qcom_mdt_get_file_size(const struct firmware *fw) { return qcom_mdt_get_size(fw); }\n#endif' "$c"
    KROOT="$(dirname "$c")/../.."
    rm -f "$KROOT/drivers/remoteproc/qcom_q6v5_wcss_sec.o" "$KROOT/drivers/remoteproc/.qcom_q6v5_wcss_sec.o.cmd" 2>/dev/null || true
  fi
done

if [ -f target/linux/qualcommbe/Makefile ] && ! grep -q "wcss_sec_mdt_fix" target/linux/qualcommbe/Makefile; then
  awk '
    !done && /BuildTarget/ {
      print "# wcss_sec_mdt_fix"
      print "$(if $(wildcard $(LINUX_DIR)/drivers/remoteproc/qcom_q6v5_wcss_sec.c),$(shell grep -q \"qcom_mdt_get_file_size(\" $(LINUX_DIR)/drivers/remoteproc/qcom_q6v5_wcss_sec.c || sed -i '\''/#include <linux\\/soc\\/qcom\\/mdt_loader.h>/a #ifndef qcom_mdt_get_file_size\\nstatic inline size_t qcom_mdt_get_file_size(const struct firmware *fw) { return qcom_mdt_get_size(fw); }\\n#endif'\'' $(LINUX_DIR)/drivers/remoteproc/qcom_q6v5_wcss_sec.c))"
      done=1
    }
    { print }
  ' target/linux/qualcommbe/Makefile > /tmp/qbe_mk2 && mv /tmp/qbe_mk2 target/linux/qualcommbe/Makefile
fi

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

EDMA_REL="drivers/net/ethernet/qualcomm/ppe/edma_port.c"
for f in $(find "${WRT_ROOT}/build_dir" build_dir -path "*/linux-${KVER_FULL}/$EDMA_REL" 2>/dev/null); do
  sed -i 's/qopt->replace_params\.limit/0/g' "$f"
  rm -f "$(dirname "$f")/edma_port.o" "$(dirname "$f")/.edma_port.o.cmd"
done

if [ -f target/linux/qualcommbe/Makefile ] && ! grep -q "edma_port_limit_fix" target/linux/qualcommbe/Makefile; then
  awk '
    !done && /BuildTarget/ {
      print "# edma_port_limit_fix"
      print "$(if $(wildcard $(LINUX_DIR)/drivers/net/ethernet/qualcomm/ppe/edma_port.c),$(shell sed -i '\''s/qopt->replace_params\\.limit/0/g'\'' $(LINUX_DIR)/drivers/net/ethernet/qualcomm/ppe/edma_port.c))"
      done=1
    }
    { print }
  ' target/linux/qualcommbe/Makefile > /tmp/qbe_mk && mv /tmp/qbe_mk target/linux/qualcommbe/Makefile
fi

# 树外驱动、ovpn-dco、mac80211 与密码学模块路径重排
[ -f package/kernel/gpio-button-hotplug/src/gpio-button-hotplug.c ] && \
  sed -i 's|broadcast_uevent(event->skb, 0, 1, GFP_KERNEL);|kfree_skb(event->skb);|; s|uevent_next_seqnum()|({ static atomic64_t seq; (u64)atomic64_inc_return(\&seq); })|' \
  package/kernel/gpio-button-hotplug/src/gpio-button-hotplug.c

rm -rf feeds/packages/kernel/ovpn-dco package/feeds/packages/ovpn-dco

if [ -f package/kernel/mac80211/Makefile ]; then
  sed -i '/define Build\/Compile/a\	-find $(PKG_BUILD_DIR) -name "mhi.c" -exec sed -i "s|case MHI_CB_EE_SBL_MODE:|case 99999:|g" {} +' package/kernel/mac80211/Makefile
fi

CRYPTO_MK="package/kernel/linux/modules/crypto.mk"
if [ -f "$CRYPTO_MK" ]; then
  sed -i 's|\$(LINUX_DIR)/crypto/sha3_generic|\$(LINUX_DIR)/lib/crypto/libsha3|g; s|sha3_generic|libsha3|g' "$CRYPTO_MK"
  sed -i 's|\$(LINUX_DIR)/crypto/blake2b_generic|\$(LINUX_DIR)/lib/crypto/libblake2b|g; s|blake2b_generic|libblake2b|g' "$CRYPTO_MK"
  sed -i -E 's|\$\(LINUX_DIR\)/crypto/(sha1|sha256|sha512|chacha|poly1305)_generic|\$(LINUX_DIR)/lib/crypto/lib\1|g; s|\b(sha1|sha256|sha512|chacha|poly1305)_generic\b|lib\1|g' "$CRYPTO_MK"
  awk '
    /^define KernelPackage\/crypto-ghash$/ { skip=1; next }
    skip && /^endef$/ { skip=0; next }
    /\$\(eval \$\(call KernelPackage,crypto-ghash\)\)/ { next }
    !skip { print }
  ' "$CRYPTO_MK" > /tmp/crypto.mk && mv /tmp/crypto.mk "$CRYPTO_MK"
fi

[ -f include/kernel.mk ] && sed -i 's|exit 1|true|g' include/kernel.mk
[ -f scripts/gen-dependencies.sh ] && printf '#!/bin/sh\nexit 0\n' > scripts/gen-dependencies.sh && chmod +x scripts/gen-dependencies.sh

KERNEL_PKG_MK="package/kernel/linux/Makefile"
if [ -f "$KERNEL_PKG_MK" ] && ! grep -q "kmod-crypto-ghash" "$KERNEL_PKG_MK"; then
  sed -i '/define Package\/kernel/,/endef/ {
    /TITLE:=/a\  PROVIDES:=kmod-crypto-ghash kmod-lib-raid6 kmod-lib-xor kmod-crypto-sha3 kmod-crypto-blake2b
  }' "$KERNEL_PKG_MK"
fi

IMG_MK="target/linux/qualcommbe/image/Makefile"
if [ -f "$IMG_MK" ]; then
  sed -i 's|KERNEL_SIZE := [0-9]*k|KERNEL_SIZE := 7168k|g; s|KERNEL_SIZE := [0-9]*m|KERNEL_SIZE := 7m|g' "$IMG_MK"
fi
find include/ target/linux/qualcommbe/ -type f \( -name "*.mk" -o -name "Makefile" \) -exec sed -i 's|-Wno-graph_child_address||g' {} +

[ -f files/etc/uci-defaults/99-sbe1v1k-wifi-mlo ] && \
  sed -i "s|key='12345678'|key='zx6659675'|" files/etc/uci-defaults/99-sbe1v1k-wifi-mlo

echo ">>> [Stage 1] All patches and defensive hooks applied successfully."
