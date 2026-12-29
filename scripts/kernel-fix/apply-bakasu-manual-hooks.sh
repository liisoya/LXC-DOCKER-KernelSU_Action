#!/usr/bin/env bash
# BakaSU manual hook 集成补丁（幂等）。
# 背景：BakaSU kernel/tools/manual_hook_check.mk 要求内核树里存在并调用：
#   fs/stat.c      ksu_handle_stat / ksu_handle_newfstat_ret / ksu_handle_fstat64_ret
#   fs/exec.c      ksu_handle_execveat（否则 3.14- 要求 ksu_handle_execve_common）
#   fs/open.c      ksu_handle_faccessat
#   kernel/reboot.c ksu_handle_sys_reboot
#   kernel/sys.c   ksu_handle_setresuid（AUTO_SETUID=y 时字符串存在即可）
# 基线树旧 KSU 钩子用 CONFIG_KSU_SUSFS 守卫；我们 defconfig 已关 SUSFS 走 MANUAL_HOOK，
# 且 BakaSU 新版钩子签名不同（sys_read 双参、static-key 变 bool），必须补 MANUAL_HOOK 调用点。
# 用法: apply-bakasu-manual-hooks.sh <内核源码目录>
set -euo pipefail
K="${1:?用法: $0 <内核源码目录>}"

log() { echo "==> $*"; }

insert_after() { # 文件 锚点行(必须唯一) 插入内容
  local f="$1" anchor="$2" block="$3"
  if grep -Fq "$block" "$f" 2>/dev/null; then log "已存在: $f"; return 0; fi
  python3 - "$f" "$anchor" "$block" <<'PY'
import sys
f, anchor, block = sys.argv[1], sys.argv[2], sys.argv[3]
s = open(f).read()
if anchor not in s:
    sys.exit(f"锚点未找到于 {f}: {anchor[:60]}")
s = s.replace(anchor, anchor + block, 1)
open(f, "w").write(s)
PY
  log "已插入: $f"
}

# ---------- fs/stat.c ----------
S="$K/fs/stat.c"
if ! grep -qF "ksu_handle_newfstat_ret" "$S"; then
  insert_after "$S" \
'	SYSCALL_DEFINE2(newfstat, unsigned int, fd, struct stat __user *, statbuf)' '' # 占位，下面单独处理
fi
# 手工精确处理 stat.c（锚点带 tab，直接 python）
python3 - "$S" <<'PY'
import sys
f = sys.argv[1]
s = open(f).read()
if "ksu_handle_newfstat_ret" in s:
    print("stat.c 已打补丁，跳过"); sys.exit(0)

decl = """#ifdef CONFIG_KSU_MANUAL_HOOK
__attribute__((hot))
extern int ksu_handle_stat(int *dfd, const char __user **filename_user,
		int *flags);

extern void ksu_handle_newfstat_ret(unsigned int *fd, struct stat __user **statbuf_ptr);
#if defined(__ARCH_WANT_STAT64) || defined(__ARCH_WANT_COMPAT_STAT64)
extern void ksu_handle_fstat64_ret(unsigned long *fd, struct stat64 __user **statbuf_ptr);
#endif
#endif

"""
# 声明插在 SYSCALL_DEFINE4(newfstatat 前
a1 = "SYSCALL_DEFINE4(newfstatat, int, dfd, const char __user *, filename,"
assert a1 in s, "newfstatat 定义未找到"
s = s.replace(a1, decl + a1, 1)

# newfstatat 调用
a2 = """SYSCALL_DEFINE4(newfstatat, int, dfd, const char __user *, filename,
		struct stat __user *, statbuf, int, flag)
{
	struct kstat stat;
	int error;

	error = vfs_fstatat(dfd, filename, &stat, flag);"""
b2 = """SYSCALL_DEFINE4(newfstatat, int, dfd, const char __user *, filename,
		struct stat __user *, statbuf, int, flag)
{
	struct kstat stat;
	int error;

#ifdef CONFIG_KSU_MANUAL_HOOK
	ksu_handle_stat(&dfd, &filename, &flag);
#endif
	error = vfs_fstatat(dfd, filename, &stat, flag);"""
assert a2 in s, "newfstatat 体未匹配"
s = s.replace(a2, b2, 1)

# newfstat 返回值钩子
a3 = """SYSCALL_DEFINE2(newfstat, unsigned int, fd, struct stat __user *, statbuf)
{
	struct kstat stat;
	int error = vfs_fstat(fd, &stat);

	if (!error)
		error = cp_new_stat(&stat, statbuf);

	return error;
}"""
b3 = """SYSCALL_DEFINE2(newfstat, unsigned int, fd, struct stat __user *, statbuf)
{
	struct kstat stat;
	int error = vfs_fstat(fd, &stat);

	if (!error)
		error = cp_new_stat(&stat, statbuf);

#ifdef CONFIG_KSU_MANUAL_HOOK
	ksu_handle_newfstat_ret(&fd, &statbuf);
#endif
	return error;
}"""
assert a3 in s, "newfstat 体未匹配"
s = s.replace(a3, b3, 1)

# fstat64 返回值钩子（32 位 su）
a4 = """SYSCALL_DEFINE2(fstat64, unsigned long, fd, struct stat64 __user *, statbuf)
{
	struct kstat stat;
	int error = vfs_fstat(fd, &stat);

	if (!error)
		error = cp_new_stat64(&stat, statbuf);

	return error;
}"""
b4 = """SYSCALL_DEFINE2(fstat64, unsigned long, fd, struct stat64 __user *, statbuf)
{
	struct kstat stat;
	int error = vfs_fstat(fd, &stat);

	if (!error)
		error = cp_new_stat64(&stat, statbuf);

#ifdef CONFIG_KSU_MANUAL_HOOK
	ksu_handle_fstat64_ret(&fd, &statbuf);
#endif
	return error;
}"""
assert a4 in s, "fstat64 体未匹配"
s = s.replace(a4, b4, 1)

# fstatat64（32 位 su）
a5 = """SYSCALL_DEFINE4(fstatat64, int, dfd, const char __user *, filename,
		struct stat64 __user *, statbuf, int, flag)
{
	struct kstat stat;
	int error;

	error = vfs_fstatat(dfd, filename, &stat, flag);"""
b5 = """SYSCALL_DEFINE4(fstatat64, int, dfd, const char __user *, filename,
		struct stat64 __user *, statbuf, int, flag)
{
	struct kstat stat;
	int error;

#ifdef CONFIG_KSU_MANUAL_HOOK
	ksu_handle_stat(&dfd, &filename, &flag);
#endif
	error = vfs_fstatat(dfd, filename, &stat, flag);"""
assert a5 in s, "fstatat64 体未匹配"
s = s.replace(a5, b5, 1)

open(f, "w").write(s)
print("stat.c 补丁完成")
PY

# ---------- fs/exec.c ----------
E="$K/fs/exec.c"
if ! grep -qF "ksu_handle_post_execveat" "$E"; then
python3 - "$E" <<'PY'
import sys
f = sys.argv[1]
s = open(f).read()
if "ksu_handle_post_execveat" in s:
    print("exec.c 已打补丁，跳过"); sys.exit(0)

decl = """#ifdef CONFIG_KSU_MANUAL_HOOK
__attribute__((hot))
extern int ksu_handle_execveat(int *fd, struct filename **filename_ptr,
		void *argv, void *envp, int *flags);
__attribute__((hot))
extern int ksu_handle_post_execveat(int *fd, struct filename **filename_ptr,
		void *argv, void *envp, int *flags, int *retval);
#endif
static int __do_execve_file(int fd, struct filename *filename,"""
a1 = "static int __do_execve_file(int fd, struct filename *filename,"
assert a1 in s, "__do_execve_file 未找到"
s = s.replace(a1, decl, 1)

# pre-hook：插在 IS_ERR(filename) return 之后（KSU_SUSFS orig_flow 块之后也要，确保 manual 下执行）
a2 = """	if (IS_ERR(filename))
		return PTR_ERR(filename);
#ifdef CONFIG_KSU_SUSFS"""
b2 = """	if (IS_ERR(filename))
		return PTR_ERR(filename);
#ifdef CONFIG_KSU_MANUAL_HOOK
	if (filename)
		ksu_handle_execveat(&fd, &filename, &argv, &envp, &flags);
#endif
#ifdef CONFIG_KSU_SUSFS"""
assert a2 in s, "exec pre-hook 锚点未匹配"
s = s.replace(a2, b2, 1)

# post-hook：主路径 return retval（out: 之后那个）改 goto out_ret，并在 out_ret 加 post 钩子
a3 = """	if (filename)
		putname(filename);
	if (displaced)
		put_files_struct(displaced);
	return retval;

out:
	if (bprm->mm) {"""
b3 = """	if (filename)
		putname(filename);
	if (displaced)
		put_files_struct(displaced);
	goto out_ret;

out:
	if (bprm->mm) {"""
assert a3 in s, "exec 主路径 return 未匹配"
s = s.replace(a3, b3, 1)

a4 = """out_ret:
	if (filename)
		putname(filename);
	return retval;
}"""
b4 = """out_ret:
#ifdef CONFIG_KSU_MANUAL_HOOK
	if (filename)
		ksu_handle_post_execveat(&fd, &filename, &argv, &envp, &flags, &retval);
#endif
	if (filename)
		putname(filename);
	return retval;
}"""
assert a4 in s, "out_ret 未匹配"
s = s.replace(a4, b4, 1)

open(f, "w").write(s)
print("exec.c 补丁完成")
PY
fi

# ---------- fs/open.c faccessat ----------
O="$K/fs/open.c"
if ! grep -qF "CONFIG_KSU_MANUAL_HOOK" "$O" || ! grep -qF "ksu_handle_faccessat(&dfd, &filename, &mode, NULL);" "$O"; then
python3 - "$O" <<'PY'
import sys
f = sys.argv[1]
s = open(f).read()
done = "CONFIG_KSU_MANUAL_HOOK" in s
if done:
    print("open.c 已有 MANUAL_HOOK，跳过"); sys.exit(0)

decl = """#ifdef CONFIG_KSU_MANUAL_HOOK
__attribute__((hot))
extern int ksu_handle_faccessat(int *dfd, const char __user **filename_user,
		int *mode, int *flags);
#endif
SYSCALL_DEFINE3(faccessat, int, dfd, const char __user *, filename, int, mode)
{
	const struct cred *old_cred;"""
a1 = """SYSCALL_DEFINE3(faccessat, int, dfd, const char __user *, filename, int, mode)
{
	const struct cred *old_cred;"""
assert a1 in s, "faccessat 未找到"
s = s.replace(a1, decl, 1)

a2 = """	int res;
	unsigned int lookup_flags = LOOKUP_FOLLOW;

#ifdef CONFIG_KSU_SUSFS"""
b2 = """	int res;
	unsigned int lookup_flags = LOOKUP_FOLLOW;

#ifdef CONFIG_KSU_MANUAL_HOOK
	ksu_handle_faccessat(&dfd, &filename, &mode, NULL);
#endif
#ifdef CONFIG_KSU_SUSFS"""
assert a2 in s, "faccessat 体锚点未匹配"
s = s.replace(a2, b2, 1)

open(f, "w").write(s)
print("open.c 补丁完成")
PY
fi

# ---------- kernel/reboot.c ----------
R="$K/kernel/reboot.c"
python3 - "$R" <<'PY'
import sys
f = sys.argv[1]
s = open(f).read()
if "CONFIG_KSU_MANUAL_HOOK" in s:
    print("reboot.c 已有 MANUAL_HOOK，跳过"); sys.exit(0)

a1 = """SYSCALL_DEFINE4(reboot, int, magic1, int, magic2, unsigned int, cmd,
		void __user *, arg)
{
	struct pid_namespace *pid_ns = task_active_pid_ns(current);
	char buffer[256];
	int ret = 0;
#ifdef CONFIG_KSU_SUSFS"""
b1 = """#ifdef CONFIG_KSU_MANUAL_HOOK
extern int ksu_handle_sys_reboot(int magic1, int magic2, unsigned int cmd, void __user **arg);
#endif

SYSCALL_DEFINE4(reboot, int, magic1, int, magic2, unsigned int, cmd,
		void __user *, arg)
{
	struct pid_namespace *pid_ns = task_active_pid_ns(current);
	char buffer[256];
	int ret = 0;
#ifdef CONFIG_KSU_MANUAL_HOOK
	ksu_handle_sys_reboot(magic1, magic2, cmd, &arg);
#endif
#ifdef CONFIG_KSU_SUSFS"""
assert a1 in s, "reboot 体未匹配"
s = s.replace(a1, b1, 1)
open(f, "w").write(s)
print("reboot.c 补丁完成")
PY

# ---------- kernel/sys.c setresuid（AUTO_SETUID=y 只需字符串存在；仍补真实调用最稳） ----------
Y="$K/kernel/sys.c"
python3 - "$Y" <<'PY'
import sys
f = sys.argv[1]
s = open(f).read()
if "CONFIG_KSU_MANUAL_HOOK" in s:
    print("sys.c 已有 MANUAL_HOOK，跳过"); sys.exit(0)

a1 = """SYSCALL_DEFINE3(setresuid, uid_t, ruid, uid_t, euid, uid_t, suid)
{
#ifdef CONFIG_KSU_SUSFS"""
b1 = """#ifdef CONFIG_KSU_MANUAL_HOOK
extern int ksu_handle_setresuid(uid_t ruid, uid_t euid, uid_t suid);
#endif

SYSCALL_DEFINE3(setresuid, uid_t, ruid, uid_t, euid, uid_t, suid)
{
#ifdef CONFIG_KSU_MANUAL_HOOK
	(void)ksu_handle_setresuid(ruid, euid, suid);
#endif
#ifdef CONFIG_KSU_SUSFS"""
assert a1 in s, "setresuid 未匹配"
s = s.replace(a1, b1, 1)
open(f, "w").write(s)
print("sys.c 补丁完成")
PY

# ---------- fs/read_write.c sys_read（新签名双参；manual 下用 bool ksu_init_rc_hook） ----------
W="$K/fs/read_write.c"
python3 - "$W" <<'PY'
import sys
f = sys.argv[1]
s = open(f).read()
if "CONFIG_KSU_MANUAL_HOOK" in s:
    print("read_write.c 已有 MANUAL_HOOK，跳过"); sys.exit(0)

a1 = """#ifdef CONFIG_KSU
extern struct static_key_true ksu_is_init_rc_hook_enabled;
extern __attribute__((cold)) int ksu_handle_sys_read(unsigned int fd);
#endif
SYSCALL_DEFINE3(read, unsigned int, fd, char __user *, buf, size_t, count)
{
	struct fd f = fdget_pos(fd);
	ssize_t ret = -EBADF;

	
#ifdef CONFIG_KSU
	if (static_branch_unlikely(&ksu_is_init_rc_hook_enabled))
		ksu_handle_sys_read(fd);
#endif"""
b1 = """#ifdef CONFIG_KSU_MANUAL_HOOK
extern bool ksu_init_rc_hook __read_mostly;
extern __attribute__((cold)) int ksu_handle_sys_read(unsigned int fd,
	char __user **buf_ptr, size_t *count_ptr);
#endif
#ifdef CONFIG_KSU_SUSFS
extern struct static_key_true ksu_is_init_rc_hook_enabled;
extern __attribute__((cold)) int ksu_handle_sys_read(unsigned int fd);
#endif
SYSCALL_DEFINE3(read, unsigned int, fd, char __user *, buf, size_t, count)
{
	struct fd f = fdget_pos(fd);
	ssize_t ret = -EBADF;

	
#ifdef CONFIG_KSU_SUSFS
	if (static_branch_unlikely(&ksu_is_init_rc_hook_enabled))
		ksu_handle_sys_read(fd);
#endif
#ifdef CONFIG_KSU_MANUAL_HOOK
	if (unlikely(ksu_init_rc_hook))
		ksu_handle_sys_read(fd, &buf, &count);
#endif"""
assert a1 in s, "sys_read 未匹配"
s = s.replace(a1, b1, 1)
open(f, "w").write(s)
print("read_write.c 补丁完成")
PY

# ---------- drivers/input/input.c ----------
I="$K/drivers/input/input.c"
python3 - "$I" <<'PY'
import sys
f = sys.argv[1]
s = open(f).read()
if "CONFIG_KSU_MANUAL_HOOK" in s:
    print("input.c 已有 MANUAL_HOOK，跳过"); sys.exit(0)

a1 = """#ifdef CONFIG_KSU
extern struct static_key_true ksu_is_input_hook_enabled;
extern int ksu_handle_input_handle_event(unsigned int *type, unsigned int *code, int *value);
#endif"""
b1 = """#ifdef CONFIG_KSU_SUSFS
extern struct static_key_true ksu_is_input_hook_enabled;
extern int ksu_handle_input_handle_event(unsigned int *type, unsigned int *code, int *value);
#endif
#ifdef CONFIG_KSU_MANUAL_HOOK
extern bool ksu_input_hook __read_mostly;
extern __attribute__((cold)) int ksu_handle_input_handle_event(
	unsigned int *type, unsigned int *code, int *value);
#endif"""
assert a1 in s, "input decl 未匹配"
s = s.replace(a1, b1, 1)

a2 = """void input_event(struct input_dev *dev,
		 unsigned int type, unsigned int code, int value)
{
	unsigned long flags;

	if (is_event_supported(type, dev->evbit, EV_MAX)) {"""
b2 = """void input_event(struct input_dev *dev,
		 unsigned int type, unsigned int code, int value)
{
	unsigned long flags;

#ifdef CONFIG_KSU_MANUAL_HOOK
	if (unlikely(ksu_input_hook))
		ksu_handle_input_handle_event(&type, &code, &value);
#endif
	if (is_event_supported(type, dev->evbit, EV_MAX)) {"""
assert a2 in s, "input_event 未匹配"
s = s.replace(a2, b2, 1)
open(f, "w").write(s)
print("input.c 补丁完成")
PY

log "BakaSU manual hooks 全部就绪"
