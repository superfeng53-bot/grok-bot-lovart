#!/bin/bash
# 冻结看门狗回归。只跑改写过路径的副本，不改仓库里的 scheduler.sh，
# 不连接生产 pid、不写 /workspace/lovart-auto、不重启任何 supercronic。
#
# 覆盖：
# 1. 墙钟空档大于 GAP_SEC（180）时立刻重启 supercronic；正好 180 秒不重启。
# 2. 官方 first/recheck 只在今日 run 日志还没有对应行时补跑。
#    dry-run / --force / 少一个空格的行不算官方行。
set -u

ROOT=$(cd "$(dirname "$0")/.." && pwd)
SRC=$ROOT/lovart-auto/scheduler.sh
EXPECT_SHA=f7bec2f2da03c9df0b7c657231f27f53ec20abc24e13f767352a16da034e0e7e
REAL_PIDF=/tmp/lovart-auto-scheduler.pid

# 2026-11-30 Asia/Shanghai，事先用 /usr/bin/date -d 算出，避免测试中途被假 date 影响。
E0830=1795998600
E0900=1796000400
E0900_PLUS_89=1796000489
E0900_PLUS_90=1796000490
E0930=1796002200
E1000=1796004000
E1030=1796005800
E1130=1796009400
E1200=1796011200
DAY=2026-11-30

die() {
  echo "FAIL: $*" >&2
  if [[ -n ${LOG:-} && -f ${LOG:-} ]]; then
    echo "---- scheduler log ----" >&2
    cat -A "$LOG" >&2 || true
  fi
  exit 1
}

sha=$(sha256sum "$SRC" | awk '{print $1}')
[[ $sha == "$EXPECT_SHA" ]] || die "仓库 scheduler.sh 哈希不是看门狗版本: $sha"
grep -q '^GAP_SEC=180$' "$SRC" || die "GAP_SEC 应仍是 180"
grep -q '^CATCHUP_GRACE_SEC=90$' "$SRC" || die "CATCHUP_GRACE_SEC 应仍是 90"
grep -q 'now - last > GAP_SEC' "$SRC" || die "空档判断应仍是大于 GAP_SEC"
grep -q 'has_official_run first' "$SRC" || die "补跑应仍看官方 first 行"
[[ ! -e $REAL_PIDF ]] || die "本机已有生产 pidfile，测试中止"

BASE=$(mktemp -d /tmp/sched-wd.XXXXXX)
DATE_NOW_FILE=$BASE/now-epoch
export DATE_NOW_FILE
SCHED=
cleanup() {
  if [[ -n ${SCHED:-} && -x ${SCHED:-} ]]; then
    "$SCHED" stop >/dev/null 2>&1 || true
  fi
  rm -rf "$BASE"
}
trap cleanup EXIT
FAKEBIN=$BASE/fakebin
mkdir -p "$FAKEBIN"
cat >"$FAKEBIN/date" <<'EOF'
#!/bin/bash
REAL=/usr/bin/date
if [[ ${1:-} == -d ]]; then
  exec "$REAL" "$@"
fi
if [[ -n ${DATE_NOW_FILE:-} && -f $DATE_NOW_FILE ]]; then
  now=$(tr -d '[:space:]' <"$DATE_NOW_FILE")
else
  now=$("$REAL" +%s)
fi
case ${1:-} in
  +%s) printf '%s\n' "$now"; exit 0 ;;
  +%F) exec "$REAL" -d "@$now" +%F ;;
esac
exec "$REAL" -d "@$now" "$@"
EOF
chmod 755 "$FAKEBIN/date"

rewrite_copy() {
  local dst=$1 auto=$2 bin=$3 pidf=$4 flag=$5 cgroup=$6 home=$7 heartbeat=$8
  python3 - "$SRC" "$dst" "$auto" "$bin" "$pidf" "$flag" "$cgroup" "$home" "$FAKEBIN" "$heartbeat" <<'PY'
import sys
src, dst, auto, bin_, pidf, flag, cgroup, home, fakebin, heartbeat = sys.argv[1:]
text = open(src, encoding="utf-8", newline="\n").read()
lines = []
for line in text.splitlines(keepends=True):
    raw = line.rstrip("\n")
    if raw.startswith("AUTO="):
        line = f"AUTO={auto}\n"
    elif raw.startswith("BIN="):
        line = f"BIN={bin_}\n"
    elif raw.startswith("PIDF="):
        line = f"PIDF={pidf}\n"
    elif raw.startswith("HEARTBEAT_SEC="):
        line = f"HEARTBEAT_SEC={heartbeat}\n"
    elif raw.startswith("QUICK_RESTART_FLAG="):
        line = f"QUICK_RESTART_FLAG={flag}\n"
    elif raw.startswith("CGROUP_PROCS="):
        line = f"CGROUP_PROCS={cgroup}\n"
    elif raw.startswith("export TZ="):
        line = f"export TZ=Asia/Shanghai LANG=C.UTF-8 HOME={home} PATH={fakebin}:/usr/bin:/bin\n"
    else:
        line = (line
                .replace("/tmp/lovart-auto.lock.pid", f"{home}/lock.pid")
                .replace("/tmp/lovart-auto.lock.holder", f"{home}/lock.holder")
                .replace("/tmp/lovart-auto.lock", f"{home}/lock")
                .replace("/tmp/lovart-auto-catchup-", f"{home}/catchup-")
                .replace("/workspace/lovart-auto/run\\.sh", "__sched_wd_no_such_run__")
                .replace("/workspace/lovart-auto/lovart_auto\\.py", "__sched_wd_no_such_py__"))
    lines.append(line)
open(dst, "w", encoding="utf-8", newline="\n").write("".join(lines))
PY
  chmod 755 "$dst"
  grep -q '/workspace/lovart-auto' "$dst" && die "副本仍指向 /workspace/lovart-auto"
  grep -q '/tmp/lovart-auto' "$dst" && die "副本仍指向生产 /tmp 路径"
  grep -q '^GAP_SEC=180$' "$dst" || die "副本把 GAP_SEC 改掉了"
}

official() {
  # 与 run.sh 无额外参数时的行一致：mode 和 (DISPLAY= 之间是两个空格。
  printf '===== %s 09:00:01 +0800 run.sh %s  (DISPLAY=:99, pid 1) =====\n' "$DAY" "$1"
}

# ---------- 补跑：只 source 函数，不启动循环 ----------
CATCH=$BASE/catch
mkdir -p "$CATCH"
CATCH_AUTO=$CATCH/credit-sched
CATCH_INV=$CATCH/invocations
mkdir -p "$CATCH_AUTO/logs"
cat >"$CATCH_AUTO/run.sh" <<EOF
#!/bin/bash
printf '%s\n' "\$1" >> '$CATCH_INV'
exit 0
EOF
chmod 755 "$CATCH_AUTO/run.sh"
rewrite_copy "$CATCH/scheduler.sh" "$CATCH_AUTO" "$FAKEBIN/unused-super" \
  "$CATCH/scheduler.pid" "$CATCH/quick-restart" "$CATCH/cgroup.procs" "$CATCH" 60
python3 - "$CATCH/scheduler.sh" "$CATCH/funcs.sh" <<'PY'
import sys
src, dst = sys.argv[1:]
text = open(src, encoding="utf-8", newline="\n").read()
marker = '\ncase "${1:-status}"'
idx = text.find(marker)
if idx < 0:
    raise SystemExit("case statement missing")
open(dst, "w", encoding="utf-8", newline="\n").write(text[: idx + 1])
PY
# shellcheck disable=SC1091
source "$CATCH/funcs.sh"
[[ $AUTO == "$CATCH_AUTO" ]] || die "source 后 AUTO 不对: $AUTO"
[[ $(date +%s) == "$(cat "$DATE_NOW_FILE" 2>/dev/null || echo missing)" || ! -f $DATE_NOW_FILE ]] || true

reset_catch() {
  rm -f "$CATCH_INV" "$CATCH"/catchup-* "$CATCH"/lock.holder "$CATCH"/lock.pid
  rm -f "$CATCH_AUTO/logs/run-$DAY.log"
  : >"$CATCH_INV"
}

set_clock() { printf '%s\n' "$1" >"$DATE_NOW_FILE"; }

wait_inv() {
  local n=$1 i
  for ((i = 0; i < 20; i++)); do
    if [[ $(wc -l <"$CATCH_INV") -ge $n ]]; then
      return 0
    fi
    sleep 0.1
  done
  return 1
}

assert_launch() {
  local epoch=$1 imm=$2 mode=$3 label=$4 out
  reset_catch
  if [[ $# -gt 4 ]]; then
    printf '%s\n' "${@:5}" >"$CATCH_AUTO/logs/run-$DAY.log"
  fi
  set_clock "$epoch"
  out=$(maybe_catchup "$epoch" "$imm") || die "$label maybe_catchup 失败"
  wait_inv 1 || die "$label 没有启动 run.sh，输出: $out"
  [[ $(wc -l <"$CATCH_INV") -eq 1 ]] || die "$label 启动了多次: $(cat "$CATCH_INV")"
  [[ $(cat "$CATCH_INV") == "$mode" ]] || die "$label 模式不对: $(cat "$CATCH_INV")"
  [[ $out == *"launching official run.sh $mode"* ]] || die "$label 日志没有补跑 $mode: $out"
}

assert_quiet() {
  local epoch=$1 imm=$2 label=$3 out
  reset_catch
  if [[ $# -gt 3 ]]; then
    printf '%s\n' "${@:4}" >"$CATCH_AUTO/logs/run-$DAY.log"
  fi
  set_clock "$epoch"
  out=$(maybe_catchup "$epoch" "$imm") || die "$label maybe_catchup 失败"
  sleep 0.4
  [[ ! -s $CATCH_INV ]] || die "$label 不应启动 run.sh: $(cat "$CATCH_INV") / $out"
  [[ $out != *"launching official run.sh"* ]] || die "$label 不应写 launching: $out"
}

assert_quiet "$E0830" 1 "08:30 未到 09:00"
assert_launch "$E0900" 1 first "09:00 整点且立刻补，没有 first 行"
assert_quiet "$E0900" 0 "09:00 无空档时还在 90 秒宽限内"
assert_quiet "$E0900_PLUS_89" 0 "过 09:00 只有 89 秒，宽限未到"
assert_launch "$E0900_PLUS_90" 0 first "过 09:00 满 90 秒且没有 first 行"
assert_launch "$E0930" 1 first "09:30 没有官方 first" \
  "===== $DAY 09:00:01 +0800 run.sh first --dry-run (DISPLAY=:99, pid 1) =====" \
  "===== $DAY 09:00:01 +0800 run.sh first --force (DISPLAY=:99, pid 1) =====" \
  "===== $DAY 09:00:01 +0800 run.sh first (DISPLAY=:99, pid 1) =====" \
  "$(official recheck)"
assert_quiet "$E0930" 1 "09:30 已有官方 first，10 点未到" "$(official first)"
assert_launch "$E1030" 0 recheck "10:30 有 first、没有 recheck" "$(official first)"
assert_quiet "$E1030" 0 "10:30 已有一行官方 recheck" "$(official first)" "$(official recheck)"
assert_launch "$E1000" 1 recheck "10:00 立刻补，有 first、没有 recheck" "$(official first)"
assert_quiet "$E1000" 0 "10:00 无空档时 recheck 还在宽限内" "$(official first)"
# launch_catchup 只要该模式已有任意一行官方记录就返回。
# 因此 10:00 的 recheck 行在，11:30 也不会再补第二次。
assert_quiet "$E1130" 0 "11:30 已有一行官方 recheck 就不再补" \
  "$(official first)" "$(official recheck)"
assert_launch "$E1130" 0 recheck "11:30 有 first、还没有 recheck 行" "$(official first)"
assert_quiet "$E1130" 1 "11:30 官方 first 与两次 recheck 都在" \
  "$(official first)" "$(official recheck)" "$(official recheck)"
assert_launch "$E1130" 1 first "11:30 即使已有 recheck，没有 first 仍只补 first" "$(official recheck)"

reset_catch
set_clock "$E0930"
echo $$ >"$CATCH/catchup-first-$DAY"
out=$(maybe_catchup "$E0930" 1) || die "进行中的补跑调用失败"
sleep 0.3
[[ ! -s $CATCH_INV ]] || die "已有补跑进程时不应再启动: $(cat "$CATCH_INV")"
[[ $out == *"already in progress"* ]] || die "进行中时应写 skip: $out"

reset_catch
set_clock "$E0930"
echo "$DAY 09:00:01 +0800 first" >"$CATCH/lock.holder"
out=$(maybe_catchup "$E0930" 1) || die "锁占用时调用失败"
sleep 0.3
[[ ! -s $CATCH_INV ]] || die "first 锁占用时不应再启动"
[[ $out == *"already in progress"* ]] || die "锁占用时应写 skip: $out"

echo "PASS catch-up only when today's official log has no corresponding row"

# ---------- 墙钟空档：完整 start / __loop ----------
GAP=$BASE/gap
mkdir -p "$GAP"
GAP_AUTO=$GAP/credit-sched
GAP_INV=$GAP/invocations
SUPER_LOG=$GAP/super.log
LOG=$GAP_AUTO/logs/scheduler.log
mkdir -p "$GAP_AUTO/logs"
cat >"$GAP_AUTO/run.sh" <<EOF
#!/bin/bash
printf 'UNEXPECTED %s\n' "\$*" >> '$GAP_INV'
exit 0
EOF
chmod 755 "$GAP_AUTO/run.sh"
cat >"$FAKEBIN/fake-supercronic" <<EOF
#!/bin/bash
printf 'start %s\n' "\$\$" >> '$SUPER_LOG'
trap 'kill \${sleep_pid:-} 2>/dev/null || true; exit 0' TERM INT
while true; do
  sleep 60 &
  sleep_pid=\$!
  wait "\$sleep_pid" || exit 0
done
EOF
chmod 755 "$FAKEBIN/fake-supercronic"
: >"$GAP/cgroup.procs"
rewrite_copy "$GAP/scheduler.sh" "$GAP_AUTO" "$FAKEBIN/fake-supercronic" \
  "$GAP/scheduler.pid" "$GAP/quick-restart" "$GAP/cgroup.procs" "$GAP" 1
# 12:00 且三条官方行都在，空档测试不应顺带补跑。
{
  official first
  official recheck
  official recheck
} >"$GAP_AUTO/logs/run-$DAY.log"
set_clock "$E1200"
export DATE_NOW_FILE

SCHED=$GAP/scheduler.sh

start_out=$("$SCHED" start) || die "start 失败: $start_out"
[[ $start_out == started\ \(loop\ pid\ * ]] || die "start 输出异常: $start_out"

wait_epoch() {
  local epoch=$1 i
  for ((i = 0; i < 50; i++)); do
    if grep -F -q "heartbeat epoch=${epoch} supercronic_pid=" "$LOG"; then
      return 0
    fi
    sleep 0.1
  done
  return 1
}

wait_epoch "$E1200" || die "没有冻结在 12:00 的心跳"
if grep -F -q 'watchdog: wall-clock gap' "$LOG"; then
  die "时钟没跳就出现了空档"
fi

set_clock $((E1200 + 180))
wait_epoch $((E1200 + 180)) || die "没有正好 +180 秒的心跳"
sleep 0.4
if grep -F -q 'watchdog: wall-clock gap' "$LOG"; then
  die "空档正好 180 秒不应重启（判断是大于 GAP_SEC）"
fi
starts=$(grep -F -c 'start supercronic' "$LOG" || true)
[[ $starts -eq 1 ]] || die "+180 秒时 supercronic 已重启，start 行数=$starts"

set_clock $((E1200 + 180 + 181))
for ((i = 0; i < 50; i++)); do
  if grep -F -q 'watchdog: wall-clock gap' "$LOG"; then
    break
  fi
  sleep 0.1
done
grep -F -q 'watchdog: wall-clock gap' "$LOG" || die "空档 181 秒没有重启 supercronic"
grep -F -q 'delta=181s' "$LOG" || die "空档秒数不是 181: $(grep -F 'watchdog:' "$LOG")"
for ((i = 0; i < 30; i++)); do
  if grep -F -q 'restart immediately to reschedule on wall clock' "$LOG"; then
    break
  fi
  sleep 0.1
done
grep -F -q 'restart immediately to reschedule on wall clock' "$LOG" || die "看门狗没有立刻重启"
if grep -F -q 'restart in 10s' "$LOG"; then
  die "空档路径不应再等 10 秒"
fi
starts=$(grep -F -c 'start supercronic' "$LOG" || true)
[[ $starts -ge 2 ]] || die "重启后没有第二次 start supercronic（$starts）"
[[ $(grep -c '^start ' "$SUPER_LOG") -ge 2 ]] || die "假 supercronic 没有被拉起第二次"
sleep 0.5
[[ ! -s $GAP_INV ]] || die "官方日志已齐时不应补跑: $(cat "$GAP_INV")"
[[ ! -e $REAL_PIDF ]] || die "测试碰到了生产 pidfile"

"$SCHED" stop >/dev/null 2>&1 || true
[[ ! -f $GAP/scheduler.pid ]] || die "stop 后 pidfile 还在"
sha256sum "$SRC" | awk '{print $1}' | grep -qx "$EXPECT_SHA" || die "跑完后仓库 scheduler.sh 变了"
[[ ! -e $REAL_PIDF ]] || die "测试结束时出现了生产 pidfile"

echo "PASS wall-clock gap above 180s restarts supercronic immediately"
