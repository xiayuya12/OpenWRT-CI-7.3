#!/bin/bash
# SPDX-License-Identifier: MIT
# Copyright (C) 2026 VIKINGYFY

set -e

TARGET_KVER_MAJOR="${TARGET_KVER_MAJOR:-7.3}"
TARGET_KVER_PATCH="${TARGET_KVER_PATCH:-.10}"
KVER_FULL="${TARGET_KVER_MAJOR}${TARGET_KVER_PATCH}"
KVER_ARCHIVE="linux-${KVER_FULL}.tar.xz"

# 探针开关：默认关闭高危覆盖与假补丁，避免冲掉 prepare 审计结果
SKIP_K73_INJECT="${SKIP_K73_INJECT:-1}"
ENABLE_UNSAFE_K73_SHIMS="${ENABLE_UNSAFE_K73_SHIMS:-0}"
K73_REPO_URL="${K73_REPO_URL:-https://github.com/OpenWRT-fanboy/OpenW1700k.git}"
K73_REPO_BRANCH="${K73_REPO_BRANCH:-kernel73}"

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

clean_kernel_obj() {
  local rel_path="$1"
  local obj_name="$2"
  local f dir
  for f in $(find "${WRT_ROOT}/build_dir" build_dir -path "*/linux-${KVER_FULL}/${rel_path}" 2>/dev/null); do
    dir="$(dirname "$f")"
    rm -f "${dir}/${obj_name}" "${dir}/.${obj_name}.cmd" 2>/dev/null || true
  done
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

  sed -i -E '/CONFIG_PACKAGE_(qt5base|qt6base|qt6quick|qt6svg|mihomo-alpha)([_=]|$)/d' ./.config
  grep -E "CONFIG_TARGET_qualcommbe|askey_sbe1v1k|KERNEL|TESTING_KERNEL|QCOM_PPE" ./.config || true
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

[ -f "${GITHUB_WORKSPACE:-}/Config/PRIVATE.txt" ] && cat "${GITHUB_WORKSPACE}/Config/PRIVATE.txt" >> ./.config
[ -n "${WRT_PACKAGE:-}" ] && printf '%b\n' "$WRT_PACKAGE" >> ./.config

if [ "$SKIP_K73_INJECT" != "1" ]; then
  echo ">>> [Kernel] Injecting Linux ${KVER_FULL} generic base..."
  rm -rf /tmp/k73
  git clone --depth=1 -b "$K73_REPO_BRANCH" "$K73_REPO_URL" /tmp/k73
  [ -f /tmp/k73/include/kernel-7.3 ] && cp -f /tmp/k73/include/kernel-7.3 "include/kernel-${TARGET_KVER_MAJOR}"
  [ -f /tmp/k73/target/linux/generic/kernel-7.3 ] && cp -f /tmp/k73/target/linux/generic/kernel-7.3 "target/linux/generic/kernel-${TARGET_KVER_MAJOR}"
  [ -f /tmp/k73/target/linux/generic/config-7.3 ] && cp -f /tmp/k73/target/linux/generic/config-7.3 "target/linux/generic/config-${TARGET_KVER_MAJOR}"
  rm -rf "target/linux/generic/patches-${TARGET_KVER_MAJOR}"
  [ -d /tmp/k73/target/linux/generic/patches-7.3 ] && cp -rf /tmp/k73/target/linux/generic/patches-7.3 "target/linux/generic/patches-${TARGET_KVER_MAJOR}"
  rm -rf /tmp/k73
else
  echo ">>> [Kernel] SKIP_K73_INJECT=1, keeping existing kernel-${TARGET_KVER_MAJOR} patches."
fi

DL_DIRS="./dl ${WRT_ROOT}/dl /mnt/build_wrt/dl"
for d in $DL_DIRS; do
  mkdir -p "$d" 2>/dev/null || true
  rm -f "$d/${KVER_ARCHIVE}" "$d/${KVER_ARCHIVE}.*" "$d/sha256sums.asc" 2>/dev/null || true
done

REAL_HASH="${LINUX_SHA256:-}"
if [ -z "$REAL_HASH" ]; then
  for hurl in \
    "https://cdn.kernel.org/pub/linux/kernel/v7.x/sha256sums.asc" \
    "https://mirrors.edge.kernel.org/pub/linux/kernel/v7.x/sha256sums.asc" \
    "https://www.kernel.org/pub/linux/kernel/v7.x/sha256sums.asc"; do
    REAL_HASH=$(curl -fsSL --retry 3 --retry-delay 2 --max-time 25 "$hurl" 2>/dev/null \
      | awk -v f="$KVER_ARCHIVE" '$2 == f || $2 ~ ("/" f "$") {print $1; exit}')
    echo "$REAL_HASH" | grep -Eq '^[0-9a-f]{64}$' && break || REAL_HASH=""
  done
fi
echo "Target ${KVER_ARCHIVE} SHA256: ${REAL_HASH:-EMPTY}"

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
      fi
      rm -f "/tmp/${KVER_ARCHIVE}"
    fi
  done
  rm -f "/tmp/${KVER_ARCHIVE}"
fi

PATCH_DIR="target/linux/qualcommbe/patches-${TARGET_KVER_MAJOR}"
if [ "$SKIP_K73_INJECT" != "1" ] || [ ! -d "$PATCH_DIR" ]; then
  rm -rf "$PATCH_DIR"
  cp -rf target/linux/qualcommbe/patches-6.18 "$PATCH_DIR"
  cp -f target/linux/qualcommbe/config-6.18 "target/linux/qualcommbe/config-${TARGET_KVER_MAJOR}"
  sed -i "s|KERNEL_PATCHVER:=6\.18|KERNEL_PATCHVER:=${TARGET_KVER_MAJOR}|g" target/linux/qualcommbe/Makefile
  sed -i "s|KERNEL_TESTING_PATCHVER:=6\.18|KERNEL_TESTING_PATCHVER:=${TARGET_KVER_MAJOR}|g" target/linux/qualcommbe/Makefile

  ls -1 "$PATCH_DIR"/034* "$PATCH_DIR"/035* "$PATCH_DIR"/*RDP433* "$PATCH_DIR"/*rdp433* 2>/dev/null || true
  rm -f "$PATCH_DIR"/0402-arm64-dts-qcom-ipq9574-add-pwm-node.patch \
        "$PATCH_DIR"/0400-dt-bindings-pwm-add-IPQ6018-binding.patch \
        "$PATCH_DIR"/0400*pwm*IPQ6018*.patch \
        "$PATCH_DIR"/0401-pwm-driver-for-qualcomm-ipq6018-pwm-block.patch \
        "$PATCH_DIR"/0401*ipq6018*pwm*.patch \
        "$PATCH_DIR"/0403-pwm-fix-period-calculation.patch \
        "$PATCH_DIR"/0349-arm64-dts-qcom-Add-IPQ9574-RDP433-port-node.patch \
        "$PATCH_DIR"/0349-arm64-dts-ipq9574-rdp433-ports.patch \
        "$PATCH_DIR"/0350-arm64-dts-qcom-add-AQR-NVMEM-node-for-IPQ9574-RDP433.patch \
        "$PATCH_DIR"/0351-arm64-dts-qcom-Add-label-to-EDMA-port-for-IPQ9574-RD*.patch \
        "$PATCH_DIR"/*-arm64-dts-qcom-*ipq5332*.patch \
        "$PATCH_DIR"/*-arm64-dts-qcom-*IPQ5332*.patch \
        "$PATCH_DIR"/*-clk-ipq5332-*.patch \
        "$PATCH_DIR"/*-phy-qcom-add-ipq5332-*.patch \
        "$PATCH_DIR"/*-net-dsa-*.patch \
        "$PATCH_DIR"/0609-net-clear-routed-dsa-offload-mark.patch \
        "$PATCH_DIR"/2029-arm64-dts-qcom-qpic-nand-topology.patch \
        "$PATCH_DIR"/2050-arm64-dts-qcom-add-wifi-node-for-IPQ5332-based-RDP44.patch \
        "$PATCH_DIR"/0699-net-ppe-keep-rtl837x-conduit-vlan-parsing-active.patch \
        "$PATCH_DIR"/9999-mdt-loader-k73-proto.patch
fi

if [ "$ENABLE_UNSAFE_K73_SHIMS" = "1" ]; then
  echo ">>> [WARN] ENABLE_UNSAFE_K73_SHIMS=1: applying compile-only PPE/stub shims."
  cat << 'EOF' > "$PATCH_DIR/9999-ppe-flowtable-k73-stubs.patch"
--- a/drivers/net/ethernet/qualcomm/ppe/ppe_flowtable.c
+++ b/drivers/net/ethernet/qualcomm/ppe/ppe_flowtable.c
@@ -1,5 +1,22 @@
 #include <net/ipv6.h>
 #include <net/tcp.h>
+
+#ifndef HAVE_PPE_K73_FLOW_STUBS
+#define HAVE_PPE_K73_FLOW_STUBS
+#define PPP_CHANNEL_CONNECT 0
+#define PPP_CHANNEL_DISCONNECT 1
+#define tunnel_type id
+#define ieee80211_ptr dev.platform_data
+struct ip6_tnl_flow_offload_key {
+	__be32 addr;
+	__be16 port;
+	bool encap;
+};
+struct ip6_tnl_flow_offload_info {
+	struct in6_addr local, remote;
+	int link;
+	u8 hop_limit;
+	u32 mtu;
+};
+static inline int dev_ip6_tnl_flow_offload(struct net_device *d,
+	struct ip6_tnl_flow_offload_key *k,
+	struct ip6_tnl_flow_offload_info *i) { return -EOPNOTSUPP; }
+static inline int ppp_register_channel_notifier(struct notifier_block *n) { return 0; }
+static inline int ppp_unregister_channel_notifier(struct notifier_block *n) { return 0; }
+#endif
 
 #include "edma_port.h"
 #include "ppe.h"
EOF

  cat << 'EOF' > "$PATCH_DIR/9999-ppe-vp-k73-cflags.patch"
--- a/drivers/net/ethernet/qualcomm/ppe/Makefile
+++ b/drivers/net/ethernet/qualcomm/ppe/Makefile
@@ -1,5 +1,7 @@
 # SPDX-License-Identifier: GPL-2.0-only
 
+ccflags-y += -DDSA_TAG_PROTO_QCA_4B=-102 -DDSA_TAG_PROTO_RTL837X_8021AD=-101 -DDSA_TAG_PROTO_QCA_8021Q=-103
+
 obj-$(CONFIG_QCOM_PPE) += qcom-ppe.o
 qcom-ppe-objs := ppe.o ppe_config.o ppe_debugfs.o ppe_port.o ppe_api.o ppe_bridge.o ppe_flow.o ppe_flowtable.o
EOF
else
  rm -f "$PATCH_DIR/9999-ppe-flowtable-k73-stubs.patch" "$PATCH_DIR/9999-ppe-vp-k73-cflags.patch"
fi

clean_kernel_obj "drivers/remoteproc/qcom_q6v5_wcss_sec.c" "qcom_q6v5_wcss_sec.o"
clean_kernel_obj "drivers/net/ethernet/qualcomm/ppe/edma_port.c" "edma_port.o"

rm -rf feeds/packages/kernel/ovpn-dco package/feeds/packages/ovpn-dco

IMG_MK="target/linux/qualcommbe/image/Makefile"
if [ -f "$IMG_MK" ]; then
  sed -i 's|KERNEL_SIZE := [0-9]*k|KERNEL_SIZE := 7168k|g; s|KERNEL_SIZE := [0-9]*m|KERNEL_SIZE := 7m|g' "$IMG_MK"
fi

if [ -n "${WIFI_MLO_KEY:-}" ] && [ -f files/etc/uci-defaults/99-sbe1v1k-wifi-mlo ]; then
  WIFI_MLO_KEY_ESC="$(escape_sed_repl "$WIFI_MLO_KEY")"
  sed -i "s|key='12345678'|key='${WIFI_MLO_KEY_ESC}'|" files/etc/uci-defaults/99-sbe1v1k-wifi-mlo
fi

echo ">>> [Stage 1] Settings applied (SKIP_K73_INJECT=${SKIP_K73_INJECT}, ENABLE_UNSAFE_K73_SHIMS=${ENABLE_UNSAFE_K73_SHIMS})."
