#!/bin/bash
# 管理 Lovart 自动检查的定时器（supercronic，用户态，不需要 root/systemd）
#   scheduler.sh start|ensure   启动（已在跑则什么都不做）—— 重启 box 后执行一次即可恢复
#   scheduler.sh stop           停止
#   scheduler.sh status         查看状态
#   scheduler.sh restart        停干净后重开（清「仍在跑」僵尸状态时用）
#
# 日志行缓冲：Go 的 supercronic 写到普通文件时不会按行刷出，只对它套 stdbuf 无效。
# start 用 util-linux script(1) 分配 PTY，输出经 script -f 立刻进入 scheduler.log。
# pidfile 里是 __loop 这个循环 bash 的 pid，不是 script 的 pid。
# util-linux script -c 会经 sh -c 启动命令（2.41 上这层 sh 会留下来当父进程）。
# start 用 exec env … bash，把 sh 替换掉，于是 __loop 的父进程就是 script。
#
# 2026-11-29 冻结补偿（生产已核实的根因，不是猜测）：
# 本进程在 /agent cgroup，box 用户写不了 /sys/fs/cgroup/background/cgroup.procs。
# 平台空闲时会暂停 / 做 VM fork：墙钟与 CLOCK_MONOTONIC 一起停。心跳是 60 秒短睡眠，
# 解冻后很快按新墙钟继续写，所以会出现「09:00 心跳还在、cron 却没打火」（例：2026-11-28
# 01:07:06–08:55:31 空档后，08:55:31 起心跳恢复，09:00:31 仍在，但无 starting）。
# supercronic v0.2.33（Go）用单调时钟做「睡到下一档」的长定时器；冻结期间单调时钟不走，
# 解冻后剩余延时仍在，09:00 墙钟已过也不会打火。11/27 11:47:44 启动到 11/28 09:00 墙钟
# 21.20 小时，心跳估算单调时间只走过约 6.43 小时。PR7 之后到本修复前，crontab 三次档
# 都没有一次 starting（上次任意 cron 打火是 11/23 10:00 recheck，且 09:35 例行已改为
# 缺 first 时不 restart supercronic，不再顺带重置定时器）。
# 对策：心跳发现墙钟空档后立刻重启 supercronic 以按当前墙钟重算未来档；若某档已过且
# 今日还没有官方 run.sh 记录，由看门狗补跑。不能单靠用户态 sleep 阻止平台冻结。
# cgroup 迁入仍是尽力而为，失败是预期，不代表冻结已修好。
set -u
AUTO=/workspace/lovart-auto
BIN=/home/box/.local/bin/supercronic
PIDF=/tmp/lovart-auto-scheduler.pid
LOG=$AUTO/logs/scheduler.log
# 诊断/看门狗心跳间隔。只影响循环里的旁路进程，不改变 crontab 时刻。
HEARTBEAT_SEC=60
# 墙钟空档超过这个阈值，视为冻结/VM pause 恢复，需要重置 supercronic 的单调时钟定时器。
GAP_SEC=180
# 无空档时，过点这么久仍无官方 starting，也补跑（防定时器静默丢失）。有空档则立刻补。
CATCHUP_GRACE_SEC=90
QUICK_RESTART_FLAG=/tmp/lovart-auto-scheduler-quick-restart
# 尽力把循环 bash 挪进 background cgroup；子进程在这之后 fork，成功时才会跟着继承。
CGROUP_PROCS=/sys/fs/cgroup/background/cgroup.procs
export TZ=Asia/Shanghai LANG=C.UTF-8 HOME=/home/box PATH=/home/box/.local/bin:/usr/local/bin:/usr/bin:/bin

running() { [[ -f $PIDF ]] && kill -0 "$(cat $PIDF)" 2>/dev/null; }

log_ts() { echo "[$(date '+%F %T %z')] $*"; }

# argv 必须正好是「$BIN -passthrough-logs $AUTO/crontab」这三项。
# 不能用 pkill -f 的子串：生产 supervisor 的 bash -c 文本里就嵌着这串命令，
# 测试副本若按 lovart-auto/crontab 去扫，会把生产循环一起杀掉。
argv_is_this_supercronic() {
  local pid=$1 n
  local -a argv=()
  [[ -r /proc/$pid/cmdline ]] || return 1
  mapfile -d '' argv <"/proc/$pid/cmdline" || true
  n=${#argv[@]}
  if (( n > 0 )) && [[ -z ${argv[n-1]} ]]; then
    unset 'argv[n-1]'
    n=$((n - 1))
  fi
  (( n == 3 )) || return 1
  [[ ${argv[0]} == "$BIN" && ${argv[1]} == "-passthrough-logs" && ${argv[2]} == "$AUTO/crontab" ]]
}

each_exact_supercronic() {
  local pid nullglob_was=0
  shopt -q nullglob && nullglob_was=1
  shopt -s nullglob
  for pid in /proc/[0-9]*; do
    pid=${pid##*/}
    if argv_is_this_supercronic "$pid"; then
      "$@" "$pid"
    fi
  done
  (( nullglob_was == 1 )) || shopt -u nullglob
}

print_exact_supercronic() {
  local pid=$1 line
  line=$(tr '\0' ' ' <"/proc/$pid/cmdline" 2>/dev/null || true)
  printf '  %s %s\n' "$pid" "$line"
}

kill_stale_runs() {
  # 杀掉超过 90 分钟的 run.sh / lovart_auto.py，避免锁与 supercronic「仍在跑」跨天
  local now stale
  now=$(date +%s)
  for pid in $(pgrep -f '/workspace/lovart-auto/run\.sh' || true); do
    stale=$(ps -o etimes= -p "$pid" 2>/dev/null | tr -d ' ')
    if [[ -n "${stale:-}" && "$stale" -gt 5400 ]]; then
      log_ts "kill stale run.sh pid=$pid etimes=${stale}s" >>"$LOG"
      kill -TERM "$pid" 2>/dev/null || true
      sleep 2
      kill -KILL "$pid" 2>/dev/null || true
    fi
  done
  for pid in $(pgrep -f '/workspace/lovart-auto/lovart_auto\.py' || true); do
    stale=$(ps -o etimes= -p "$pid" 2>/dev/null | tr -d ' ')
    if [[ -n "${stale:-}" && "$stale" -gt 5400 ]]; then
      log_ts "kill stale lovart_auto.py pid=$pid etimes=${stale}s" >>"$LOG"
      kill -TERM "$pid" 2>/dev/null || true
      sleep 2
      kill -KILL "$pid" 2>/dev/null || true
    fi
  done
}

stop_all() {
  kill_stale_runs
  if running; then
    local loop
    loop=$(cat "$PIDF")
    # 先杀 supercronic 子进程，再杀托管循环
    pkill -TERM -P "$loop" 2>/dev/null || true
    kill -TERM "$loop" 2>/dev/null || true
    sleep 2
    pkill -KILL -P "$loop" 2>/dev/null || true
    kill -KILL "$loop" 2>/dev/null || true
    rm -f "$PIDF"
  fi
  # 兜底：只杀掉 argv 与本实例完全一致的残留 supercronic，不影响别的目录或 bash -c。
  each_exact_supercronic kill -TERM --
  rm -f /tmp/lovart-auto.lock.pid /tmp/lovart-auto.lock.holder
  rm -f "$QUICK_RESTART_FLAG"
}

# 官方每日档（无额外参数）在今日 run 日志里的起始行。dry-run / --force 不算。
has_official_run() {
  local mode=$1 today f
  today=$(date +%F)
  f="$AUTO/logs/run-$today.log"
  [[ -f $f ]] && grep -F " run.sh ${mode}  (DISPLAY=" "$f" >/dev/null
}

official_run_count() {
  local mode=$1 today f
  today=$(date +%F)
  f="$AUTO/logs/run-$today.log"
  if [[ -f $f ]]; then
    grep -cF " run.sh ${mode}  (DISPLAY=" "$f" || true
  else
    echo 0
  fi
}

due_today_epoch() {
  # $1=小时 $2=分钟，今日该墙钟时刻的 epoch（TZ=Asia/Shanghai）
  date -d "$(date +%F) $1:$2:00" +%s
}

lock_is_mode() {
  local mode=$1 holder
  holder=$(cat /tmp/lovart-auto.lock.holder 2>/dev/null || true)
  [[ -n $holder && $holder == *" $mode"* ]]
}

catchup_in_flight() {
  local mode=$1 today stamp spid
  today=$(date +%F)
  stamp=/tmp/lovart-auto-catchup-${mode}-${today}
  [[ -f $stamp ]] || return 1
  spid=$(tr -d ' \n' <"$stamp" 2>/dev/null || true)
  [[ -n $spid ]] && kill -0 "$spid" 2>/dev/null
}

launch_catchup() {
  local mode=$1 why=$2 today stamp pid
  today=$(date +%F)
  stamp=/tmp/lovart-auto-catchup-${mode}-${today}
  if has_official_run "$mode"; then
    return 0
  fi
  if lock_is_mode "$mode" || catchup_in_flight "$mode"; then
    log_ts "catch-up: $mode already in progress, skip ($why)"
    return 0
  fi
  log_ts "catch-up: launching official run.sh $mode ($why)"
  # run.sh 自己写 run-YYYY-MM-DD.log，并 flock /tmp/lovart-auto.lock
  nohup "$AUTO/run.sh" "$mode" >/dev/null 2>&1 &
  pid=$!
  echo "$pid" >"$stamp"
  log_ts "catch-up: started run.sh $mode pid=$pid stamp=$stamp"
}

# $1=now epoch  $2=1 表示刚发现空档或刚拉起，到期就立刻补；0 表示再等 CATCHUP_GRACE_SEC
maybe_catchup() {
  local now=$1 immediate=${2:-0} grace today_9 today_10 today_11 n_recheck
  grace=0
  (( immediate == 1 )) || grace=$CATCHUP_GRACE_SEC
  today_9=$(due_today_epoch 9 0)
  today_10=$(due_today_epoch 10 0)
  today_11=$(due_today_epoch 11 0)
  if (( now >= today_9 + grace )) && ! has_official_run first; then
    launch_catchup first "09:00 missed; now=$(date -d "@$now" '+%F %T %z' 2>/dev/null || echo "$now")"
    return 0
  fi
  has_official_run first || return 0
  n_recheck=$(official_run_count recheck)
  n_recheck=${n_recheck:-0}
  if (( now >= today_11 + grace )) && (( n_recheck < 2 )); then
    launch_catchup recheck "11:00 missed; official_recheck_count=$n_recheck"
    return 0
  fi
  if (( now >= today_10 + grace )) && (( n_recheck < 1 )); then
    launch_catchup recheck "10:00 missed; official_recheck_count=$n_recheck"
    return 0
  fi
}

# __loop 只应由 start 经 script 拉起。stdout 必须是 PTY，否则日志会再次堵在用户态缓冲里。
run_loop() {
  # 只有 start 经 script 拉起时才带这个标记，避免有人在终端里直接跑 __loop 写掉 pidfile。
  if [[ "${LOVART_SCHEDULER_LOOP:-}" != 1 ]]; then
    echo "usage: $0 start|ensure|stop|restart|status" >&2
    exit 64
  fi
  if [[ ! -t 1 ]]; then
    log_ts "scheduler __loop refused: stdout is not a pty" >>"$LOG"
    exit 1
  fi
  # 关掉作业监控，避免「Terminated」写进日志；关掉输出后处理，避免 PTY 把 LF 变成 CR LF。
  set +m
  stty -opost 2>/dev/null || true
  echo $$ > "$PIDF"
  local ts cg_pid
  ts=$(date '+%F %T %z')
  cg_pid=$$
  # 重定向失败（文件不存在或服务用户不可写）不能把 shell 的报错灌进日志，也不能中止循环。
  if { echo "$cg_pid" >>"$CGROUP_PROCS"; } 2>/dev/null; then
    echo "[$ts] cgroup best-effort: moved pid=$cg_pid into $CGROUP_PROCS (diagnostic only; not a freeze fix)"
  else
    echo "[$ts] cgroup best-effort: could not move pid=$cg_pid into $CGROUP_PROCS (expected if not writable; not a freeze fix)"
  fi
  local child="" hb="" rc
  trap 'kill ${child:-} ${hb:-} 2>/dev/null || true; exit 0' TERM INT
  while true; do
    echo "[$(date '+%F %T %z')] start supercronic"
    # stdin 保持 /dev/null，和改 PTY 之前一样，避免任务从终端读到输入。
    # 内部标记不传给任务。
    env -u LOVART_SCHEDULER_LOOP "$BIN" -passthrough-logs "$AUTO/crontab" </dev/null &
    child=$!
    # 心跳是旁路：supercronic 一退出，wait 立刻返回，再杀掉心跳。
    # 发现冻结空档时会 TERM supercronic 并置 QUICK_RESTART_FLAG，循环立即重拉以重算墙钟定时器。
    (
      trap 'kill ${sp:-} 2>/dev/null || true; exit 0' TERM INT
      sp=
      last=$(date +%s)
      # 刚拉起时也看一眼是否已过点未跑（例如解冻后立刻重启 supercronic）。
      maybe_catchup "$last" 1
      while kill -0 "$child" 2>/dev/null; do
        sleep "$HEARTBEAT_SEC" &
        sp=$!
        wait "$sp" || exit 0
        kill -0 "$child" 2>/dev/null || exit 0
        now=$(date +%s)
        echo "[$(date '+%F %T %z')] heartbeat epoch=$now supercronic_pid=$child"
        if (( now - last > GAP_SEC )); then
          echo "[$(date '+%F %T %z')] watchdog: wall-clock gap detected last=$last now=$now delta=$((now-last))s (≥${GAP_SEC}s); reset supercronic timers and catch up missed jobs"
          maybe_catchup "$now" 1
          : >"$QUICK_RESTART_FLAG"
          kill -TERM "$child" 2>/dev/null || true
          exit 0
        fi
        maybe_catchup "$now" 0
        last=$now
      done
    ) </dev/null &
    hb=$!
    wait "$child"
    rc=$?
    kill -TERM "$hb" 2>/dev/null || true
    wait "$hb" 2>/dev/null || true
    if [[ -f $QUICK_RESTART_FLAG ]]; then
      rm -f "$QUICK_RESTART_FLAG"
      echo "[$(date '+%F %T %z')] supercronic exited $rc after watchdog gap; restart immediately to reschedule on wall clock"
    else
      echo "[$(date '+%F %T %z')] supercronic exited $rc, restart in 10s"
      sleep 10
    fi
  done
}

case "${1:-status}" in
  start|ensure)
    kill_stale_runs
    if running; then
      log_ts "ensure: already running (loop pid $(cat $PIDF))" >>"$LOG"
      echo "already running (loop pid $(cat $PIDF))"
      exit 0
    fi
    mkdir -p "$AUTO/logs"
    # -q 不在 stdout 写 Script started/done；-f 每次从 PTY 读到数据就 fflush 到日志。
    # typescript 丢到 /dev/null，日志只用 script 自己的 stdout，避免横幅和双写。
    loop_cmd=$(printf 'exec env LOVART_SCHEDULER_LOOP=1 bash %q __loop' "$0")
    nohup setsid script -q -f -e -c "$loop_cmd" /dev/null >>"$LOG" 2>&1 </dev/null &
    sleep 1
    if running; then
      log_ts "ensure: started (loop pid $(cat $PIDF))" >>"$LOG"
      echo "started (loop pid $(cat $PIDF))"
    else
      echo "FAILED to start, see $LOG"
      exit 1
    fi
    ;;
  __loop)
    run_loop
    ;;
  stop)
    stop_all
    echo stopped
    ;;
  restart)
    stop_all
    sleep 1
    exec "$0" start
    ;;
  status)
    if running; then
      echo "running (loop pid $(cat $PIDF))"
      each_exact_supercronic print_exact_supercronic
      [[ -f /tmp/lovart-auto.lock.holder ]] && echo "lock holder: $(cat /tmp/lovart-auto.lock.holder) pid=$(cat /tmp/lovart-auto.lock.pid 2>/dev/null)"
    else echo "NOT running → run: $AUTO/scheduler.sh start"; fi
    ;;
  *) echo "usage: $0 start|ensure|stop|restart|status"; exit 64 ;;
esac
