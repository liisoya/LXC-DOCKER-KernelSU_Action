#!/usr/bin/env bash
# 为 Xiaomi MIX (lithium / msm8996) 4.4 内核写入 Docker 运行所需配置增量
#
# 设计原则（为什么不是照抄 4.19 的清单）：
#   1) 真机 /proc/config.gz 与内核实际能力不一致：实测 overlay/memcg/blkio/cpuset
#      均可用，但 config.gz 里写成 "is not set"。所以本脚本以「真机探针 + /proc/cgroups
#      + /proc/net/ip_tables_matches/targets」得出的缺口为准，只补真正缺的项。
#   2) 该树是 4.4 版本号 + 向上回移的 cgroup 目录结构（kernel/cgroup/cgroup.c），
#      符号集合与纯 4.4 或纯 4.19 都不同，因此每个选项写前先校验源码树里存在该 Kconfig
#      符号，不存在就跳过并计数，避免把无效行写进 defconfig。
#   3) 幂等：先删同名行（含 "# CONFIG_x is not set"）再追加。
#
# 用法: add-lithium-docker-config.sh <defconfig或.config路径> <内核源码目录> [ENABLE_USER_NS:true|false] [ENABLE_UFW_FAIL2BAN:true|false]
set -euo pipefail

CONFIG_FILE="${1:?用法: $0 <config 路径> <内核源码目录> [USER_NS] [UFW]}"
KERNEL_DIR="${2:?用法: $0 <config 路径> <内核源码目录> [USER_NS] [UFW]}"
ENABLE_USER_NS="${3:-false}"
ENABLE_UFW_FAIL2BAN="${4:-false}"

[ -f "$CONFIG_FILE" ] || { echo "错误: config 不存在: $CONFIG_FILE" >&2; exit 1; }
[ -d "$KERNEL_DIR" ] || { echo "错误: 内核源码目录不存在: $KERNEL_DIR" >&2; exit 1; }

KERNEL_DIR="$(cd "$KERNEL_DIR" && pwd)"

# 收集源码树里全部 Kconfig 符号名（形如 "config FOO"）
SYMBOLS="$(mktemp)"
trap 'rm -f "$SYMBOLS"' EXIT
find "$KERNEL_DIR" -maxdepth 3 \( -name 'Kconfig*' -o -name '.config' \) -type f -print0 2>/dev/null \
  | xargs -0 grep -hE '^[[:space:]]*config[[:space:]]+[A-Z0-9_]+' 2>/dev/null \
  | awk '{print $2}' | sort -u > "$SYMBOLS"

has_symbol() { grep -qx "$1" "$SYMBOLS"; }

added=0
skipped=0

set_opt() {
  local key="${1#CONFIG_}" val="$2"
  if ! has_symbol "$key"; then
    printf '  跳过(源码树无此符号): %s=%s\n' "CONFIG_$key" "$val"
    skipped=$((skipped + 1))
    return 0
  fi
  sed -i "/^\(# \)\?CONFIG_${key}[= ]/d" "$CONFIG_FILE"
  printf 'CONFIG_%s=%s\n' "$key" "$val" >> "$CONFIG_FILE"
  added=$((added + 1))
}

set_disabled() {
  local key="${1#CONFIG_}"
  if ! has_symbol "$key"; then
    printf '  跳过(源码树无此符号): # CONFIG_%s is not set\n' "$key"
    skipped=$((skipped + 1))
    return 0
  fi
  sed -i "/^\(# \)\?CONFIG_${key}[= ]/d" "$CONFIG_FILE"
  printf '# CONFIG_%s is not set\n' "$key" >> "$CONFIG_FILE"
  added=$((added + 1))
}

echo "==> 写入 Docker 增量到 $CONFIG_FILE（源码树: $KERNEL_DIR）"
echo "==> Kconfig 符号总数: $(wc -l < "$SYMBOLS")"

# ---------------------------------------------------------------- 命名空间
# runc 每次运行都会创建 pid/uts/ipc 命名空间，缺一个就直接失败
# 真机 /proc/self/ns 实测只有 cgroup/mnt/net → 这三项确实缺失
echo "--- 命名空间 ---"
set_opt CONFIG_NAMESPACES y
set_opt CONFIG_PID_NS y
set_opt CONFIG_UTS_NS y
set_opt CONFIG_IPC_NS y
if [ "$ENABLE_USER_NS" = "true" ]; then
  set_opt CONFIG_USER_NS y
else
  echo "  跳过 USER_NS（rootful docker 不需要，减少攻击面）"
fi

# ---------------------------------------------------------------- cgroup
# 实测 /proc/cgroups 已有 cpu/cpuacct/cpuset/blkio/memory/freezer/schedtune，
# 缺 device 与 pids 两个：device 决定 runc 的设备白名单，pids 决定 --pids-limit
echo "--- cgroup ---"
set_opt CONFIG_CGROUPS y
set_opt CONFIG_CGROUP_DEVICE y
set_opt CONFIG_CGROUP_PIDS y
set_opt CONFIG_CGROUP_FREEZER y
set_opt CONFIG_CGROUP_SCHED y
set_opt CONFIG_FAIR_GROUP_SCHED y
set_opt CONFIG_CPUSETS y
set_opt CONFIG_CGROUP_CPUACCT y
set_opt CONFIG_MEMCG y
set_opt CONFIG_BLK_CGROUP y

# ---------------------------------------------------------------- 网络
# 实测 ip_tables_matches 缺 addrtype（docker 的 DOCKER-USER/SNAT 规则会用到），
# 缺 veth 则 docker0 网桥无法建容器端
echo "--- 网络 ---"
set_opt CONFIG_VETH y
set_opt CONFIG_BRIDGE y
set_opt CONFIG_BRIDGE_NETFILTER y
set_opt CONFIG_NETFILTER y
set_opt CONFIG_NETFILTER_ADVANCED y
set_opt CONFIG_NF_CONNTRACK y
set_opt CONFIG_IP_NF_IPTABLES y
set_opt CONFIG_IP_NF_FILTER y
set_opt CONFIG_NF_NAT y
set_opt CONFIG_IP_NF_NAT y
set_opt CONFIG_IP_NF_TARGET_MASQUERADE y
set_opt CONFIG_NETFILTER_XT_MATCH_ADDRTYPE y
set_opt CONFIG_NETFILTER_XT_MATCH_CONNTRACK y
set_opt CONFIG_NETFILTER_XT_MATCH_STATE y
set_opt CONFIG_NETFILTER_XT_TARGET_TCPMSS y
set_opt CONFIG_NETFILTER_XT_TARGET_CHECKSUM y
set_opt CONFIG_NETFILTER_XT_TARGET_MASQUERADE y
# 4.4 的 IPv4 NAT 还依赖这两个历史符号
set_opt CONFIG_NF_NAT_IPV4 y
set_opt CONFIG_NF_NAT_NEEDED y

# ---------------------------------------------------------------- IPC / 文件系统
echo "--- IPC 与文件系统 ---"
set_opt CONFIG_SYSVIPC y
set_opt CONFIG_POSIX_MQUEUE y
set_opt CONFIG_OVERLAY_FS y
set_opt CONFIG_TMPFS_XATTR y
set_opt CONFIG_TMPFS_POSIX_ACL y
set_opt CONFIG_DEVTMPFS y
set_opt CONFIG_KEYS y
set_opt CONFIG_SECCOMP y
set_opt CONFIG_SECCOMP_FILTER y

# Android 的 paranoid network 会按 gid 限制网络访问，容器内会直接没网
set_disabled CONFIG_ANDROID_PARANOID_NETWORK

# ---------------------------------------------------------------- 可选加固
if [ "$ENABLE_UFW_FAIL2BAN" = "true" ]; then
  echo "--- 可选: UFW/fail2ban ---"
  for k in NETFILTER_XT_MATCH_COMMENT NETFILTER_XT_MATCH_MULTIPORT \
           NETFILTER_XT_MATCH_HASHLIMIT NETFILTER_XT_MATCH_LIMIT \
           NETFILTER_XT_MATCH_RECENT NETFILTER_XT_MATCH_OWNER \
           NETFILTER_XT_MATCH_PKTTYPE NETFILTER_XT_MATCH_MARK \
           NETFILTER_XT_TARGET_MARK NETFILTER_XT_TARGET_REJECT \
           NETFILTER_XT_TARGET_LOG IP_SET; do
    set_opt "CONFIG_$k" y
  done
else
  echo "  跳过 UFW/fail2ban（ENABLE_UFW_FAIL2BAN != true）"
fi

echo "==> 完成：写入 $added 项，跳过 $skipped 项（源码树无对应符号）"
