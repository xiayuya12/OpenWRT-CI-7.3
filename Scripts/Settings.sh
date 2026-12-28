#!/bin/bash
# SPDX-License-Identifier: MIT
# Copyright (C) 2026 VIKINGYFY

set -e

TARGET_KVER_MAJOR="${TARGET_KVER_MAJOR:-7.3}"
TARGET_KVER_PATCH="${TARGET_KVER_PATCH:-.10}"
KVER_FULL="${TARGET_KVER_MAJOR}${TARGET_KVER_PATCH}"
KVER_ARCHIVE="linux-${KVER_FULL}.tar.xz"

# 底座切换：默认改用 hurrian/openwrt-w1700k qualcommbe-7.3（HEAD 3567bad8c49f87328d9085a43edaa95a301d193c）
USE_HURRIAN_BASE="${USE_HURRIAN_BASE:-1}"
SYNC_KERNEL_TARBALL="${SYNC_KERNEL_TARBALL:-0}"
ALLOW_IGNORE_ERRORS="${ALLOW_IGNORE_ERRORS:-0}"
ENABLE_UNSAFE_K73_SHIMS="${ENABLE_UNSAFE_K73_SHIMS:-0}"

K73_REPO_URL="${K73_REPO_URL:-https://github.com/hurrian/openwrt-w1700k.git}"
K73_REPO_BRANCH="${K73_REPO_BRANCH:-qualcommbe-7.3}"
K73_LOCAL_DIR="${K73_LOCAL_DIR:-}"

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
  if [ "$ALLOW_IGNORE_ERRORS" = "1" ]; then
    echo "CONFIG_IGNORE_ERRORS=y" >> ./.config
  fi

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

  sed -i -E '/CONFIG_PACKAGE_(qt5base|qt6base|qt6quick|qt6svg|
