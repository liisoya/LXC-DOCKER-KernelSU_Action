#!/system/bin/sh
# verify-droidspaces.sh — 内核 droidspaces/docker 能力验收探针（真机功能级，不读 config.gz）
# 用法: sh verify-droidspaces.sh
P=0; F=0
ck() { # ck 名称 命令...
  name="$1"; shift
  if "$@" >/dev/null 2>&1; then echo "PASS  $name"; P=$((P+1)); else echo "FAIL  $name"; F=$((F+1)); fi
}
echo "== kernel: $(uname -r)"
ck user_ns        sh -c 'unshare -U true'
ck pid_ns         sh -c 'unshare -p --fork true'
ck net_ns         sh -c 'unshare -n true'
ck ipc_ns         sh -c 'unshare -i true'
ck uts_ns         sh -c 'unshare -u true'
ck macvlan        sh -c 'ip link add _vt link wlan0 type macvlan mode bridge && ip link del _vt'
ck ipvlan         sh -c 'ip link add _vi link wlan0 type ipvlan mode l2 && ip link del _vi'
ck veth           sh -c 'ip link add _va type veth peer name _vb && ip link del _va'
ck bridge         sh -c 'ip link add _vb0 type bridge && ip link del _vb0'
ck tun            sh -c 'test -e /dev/net/tun || (ip link add _vtun0 type tun && ip link del _vtun0)'
ck overlayfs      sh -c 'mkdir -p /data/local/tmp/ov/{a,b,c} && mount -t overlay overlay -o lowerdir=/data/local/tmp/ov/a,upperdir=/data/local/tmp/ov/b,workdir=/data/local/tmp/ov/c ovmnt 2>/dev/null || (mkdir -p /mnt/ov && mount -t overlay overlay -o lowerdir=/data/local/tmp/ov/a,upperdir=/data/local/tmp/ov/b,workdir=/data/local/tmp/ov/c /mnt/ov) && umount -l /data/local/tmp/ov/mnt 2>/dev/null; umount -l /mnt/ov; rm -rf /data/local/tmp/ov'
ck cfs_bandwidth  sh -c 'test -f /dev/cpuctl/cpu.cfs_quota_us || ls /sys/fs/cgroup/*/cpu*/cpu.cfs_quota_us >/dev/null 2>&1'
ck cgroup_devices sh -c 'grep -q devices /proc/cgroups'
ck cgroup_pids    sh -c 'grep -q pids /proc/cgroups'
ck sysvipc        sh -c 'test -f /proc/sysvipc/shm && test -f /proc/sysvipc/sem && test -f /proc/sysvipc/msg'
ck seccomp_filter sh -c 'grep -q "^Seccomp:" /proc/self/status'
ck iptables_nat   sh -c 'iptables -t nat -L -n >/dev/null 2>&1'
ck xt_comment     sh -c 'iptables -A FORWARD -m comment --comment t -j ACCEPT && iptables -D FORWARD -m comment --comment t -j ACCEPT'
ck xt_ipset       sh -c 'ipset create _t hash:ip 2>/dev/null && ipset destroy _t || modprobe ip_set 2>/dev/null && ipset create _t hash:ip && ipset destroy _t'
ck masquerade     sh -c 'iptables -t nat -A POSTROUTING -j MASQUERADE && iptables -t nat -D POSTROUTING -j MASQUERADE'
ck docker_engine  sh -c '/data/local/tmp/docker-bin27/docker -H unix:///data/docker-root/docker.sock info >/dev/null'
ck docker_running sh -c '[ "$(/data/local/tmp/docker-bin27/docker -H unix:///data/docker-root/docker.sock ps -q | wc -l)" -ge 8 ]'
ck root_daemon    sh -c 'ls /data/adb/ksu >/dev/null && ls /data/adb/ksud >/dev/null'
echo "== PASS=$P FAIL=$F"
