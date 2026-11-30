#!/usr/bin/env python3
"""FAKE DATA / 假数据。already_done 不重写、不重发当日日报。

当天 pending 已空时，lovart_auto.py 直接退出：
不改已有的中文日报、日报 JSON、运行日志，也不在 stdout 里再带一份 message_zh。
summary 已在时也不重写。缺 summary 时只补 JSON 摘要，仍然不动中文日报。

只走 --dry-run，输出在临时目录。不读、不写生产 state。
"""
from __future__ import annotations

import json
import os
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
PY = ROOT / "lovart-auto" / "lovart_auto.py"
D = "2099-03-02"
ZH_SENTINEL = "## SENTINEL 日报\n这一份已经发出，already_done 不得重写或重发。\n"
LOG_SENTINEL = "# sentinel log\n"
REPORT_SENTINEL = {"sentinel": "daily-report-json", "date": D}

FAILURES: list[str] = []


def fail(name: str, detail: str) -> None:
    FAILURES.append(name)
    print(f"FAIL {name}: {detail}", file=sys.stderr)


def ok(name: str) -> None:
    print(f"PASS {name}")


def account() -> dict:
    return {
        "class": "充值",
        "email": "acct101@example.test",
        "balance": 80,
        "deprecated": False,
        "consecutive_miss_days": 0,
        "history": [],
        "today_remaining": None,
    }


def state(profiles: list[int]) -> dict:
    return {
        "_comment": "FAKE DATA / 假数据",
        "accounts": {"101": account()},
        "pending_today": {
            "date": D,
            "attempt_done": 1,
            "profiles": profiles,
            "report_sent": True,
        },
    }


def write_json(path: Path, obj: dict) -> None:
    path.write_text(json.dumps(obj, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")


def seed(out: Path, profiles: list[int], with_summary: bool) -> None:
    write_json(out / "state-src.json", state(profiles))
    write_json(out / "lovart-daily-credits-state.json", state(profiles))
    (out / f"lovart-daily-credits-report-{D}-zh.md").write_text(ZH_SENTINEL, encoding="utf-8")
    write_json(out / f"lovart-daily-credits-report-{D}.json", REPORT_SENTINEL)
    (out / "lovart-daily-credits-log.md").write_text(LOG_SENTINEL, encoding="utf-8")
    if with_summary:
        write_json(out / f"summary-{D}.json", {"sentinel": "summary", "message_zh": "已发送的日报"})
    write_json(
        out / f"lovart-daily-credits-results-{D}.json",
        {
            "_comment": "FAKE DATA / 假数据",
            "date": D,
            "attempt": 1,
            "accounts": [
                {
                    "profile": 101,
                    "status": "ok",
                    "bonus": 100,
                    "class_after": "充值",
                    "claimed_time": "09:01",
                    "total_balance": 80,
                    "plan": "Starter",
                    "attempt": 1,
                    "note": "fake",
                }
            ],
            "class_changes": [],
            "new_deprecated": [],
        },
    )


def run(out: Path, extra_env: dict | None = None) -> subprocess.CompletedProcess[str]:
    env = {
        "PATH": os.environ.get("PATH", "/usr/bin:/bin"),
        "HOME": str(out),
        "TZ": "Asia/Shanghai",
        "LANG": "C.UTF-8",
        "PYTHONHASHSEED": "0",
    }
    if extra_env:
        env.update(extra_env)
    return subprocess.run(
        [
            sys.executable,
            str(PY),
            "first",
            "--dry-run",
            "--out-dir",
            str(out),
            "--state-src",
            str(out / "state-src.json"),
            "--today",
            D,
        ],
        cwd=str(ROOT),
        env=env,
        text=True,
        capture_output=True,
        timeout=60,
    )


def assert_unchanged(name: str, out: Path, summary_existed: bool) -> None:
    zh = out / f"lovart-daily-credits-report-{D}-zh.md"
    report = out / f"lovart-daily-credits-report-{D}.json"
    log = out / "lovart-daily-credits-log.md"
    if zh.read_text(encoding="utf-8") != ZH_SENTINEL:
        fail(name, "中文日报被改写了")
        return
    if json.loads(report.read_text(encoding="utf-8")) != REPORT_SENTINEL:
        fail(name, "日报 JSON 被改写了")
        return
    if log.read_text(encoding="utf-8") != LOG_SENTINEL:
        fail(name, "运行日志被追加，等于又记了一次日报")
        return
    summary = out / f"summary-{D}.json"
    if summary_existed:
        got = json.loads(summary.read_text(encoding="utf-8"))
        if got != {"sentinel": "summary", "message_zh": "已发送的日报"}:
            fail(name, f"已有 summary 被改写: {got}")
            return
    state_now = json.loads((out / "lovart-daily-credits-state.json").read_text(encoding="utf-8"))
    if state_now["pending_today"].get("report_sent") is not True:
        fail(name, f"report_sent 被改动: {state_now['pending_today']}")
        return
    ok(name)


def test_already_done_keeps_report() -> None:
    name = "already_done_does_not_resend"
    with tempfile.TemporaryDirectory(prefix="sched-already-done-") as raw:
        out = Path(raw)
        seed(out, [], with_summary=True)
        proc = run(out)
        if proc.returncode != 0:
            fail(name, f"rc={proc.returncode} stderr={proc.stderr} stdout={proc.stdout}")
            return
        try:
            payload = json.loads(proc.stdout)
        except json.JSONDecodeError:
            fail(name, f"stdout 不是一条 JSON: {proc.stdout!r}")
            return
        if payload.get("exit") != "already_done":
            fail(name, f"exit={payload.get('exit')!r} stdout={proc.stdout!r}")
            return
        if "message_zh" in payload:
            fail(name, f"already_done 仍输出了日报正文: {payload}")
            return
        assert_unchanged(name, out, True)


def test_missing_summary_still_keeps_zh() -> None:
    name = "already_done_backfill_summary_keeps_zh"
    with tempfile.TemporaryDirectory(prefix="sched-already-done-") as raw:
        out = Path(raw)
        seed(out, [], with_summary=False)
        proc = run(out)
        if proc.returncode != 0:
            fail(name, f"rc={proc.returncode} stderr={proc.stderr} stdout={proc.stdout}")
            return
        try:
            payload = json.loads(proc.stdout)
        except json.JSONDecodeError:
            fail(name, f"stdout 不是一条 JSON: {proc.stdout!r}")
            return
        if payload.get("exit") != "already_done":
            fail(name, f"exit={payload.get('exit')!r}")
            return
        summary = json.loads((out / f"summary-{D}.json").read_text(encoding="utf-8"))
        if "message_zh" not in summary:
            fail(name, "缺 summary 时没有补写摘要")
            return
        assert_unchanged(name, out, False)


def test_pending_day_writes_report() -> None:
    """还有 pending 时会写新日报。用来确认上一则不是「测试没检查到写入」。"""
    name = "pending_day_writes_zh_report"
    with tempfile.TemporaryDirectory(prefix="sched-already-done-") as raw:
        out = Path(raw)
        seed(out, [101], with_summary=True)
        fake = out / "fake.json"
        write_json(
            fake,
            {
                "101": {
                    "status": "miss",
                    "bonus": None,
                    "today_remaining": 70,
                    "total_balance": None,
                    "balance": None,
                    "topbar_lightning": None,
                    "plan": "Starter",
                    "note": "fake miss",
                }
            },
        )
        proc = run(out, {"LOVART_AUTO_FAKE": str(fake), "LOVART_AUTO_FAKE_NOW": f"{D}T09:05:00"})
        if proc.returncode != 0:
            fail(name, f"rc={proc.returncode} stderr={proc.stderr} stdout={proc.stdout}")
            return
        try:
            payload = json.loads(proc.stdout)
        except json.JSONDecodeError:
            fail(name, f"stdout 不是一条 JSON: {proc.stdout!r}")
            return
        if payload.get("exit") == "already_done":
            fail(name, "仍有 pending 时不应 already_done")
            return
        zh = (out / f"lovart-daily-credits-report-{D}-zh.md").read_text(encoding="utf-8")
        if zh == ZH_SENTINEL or "日报" not in zh:
            fail(name, "pending 当天没有写出新的中文日报")
            return
        ok(name)


def main() -> int:
    test_already_done_keeps_report()
    test_missing_summary_still_keeps_zh()
    test_pending_day_writes_report()
    if FAILURES:
        print(f"{len(FAILURES)} failed", file=sys.stderr)
        return 1
    print("PASS already_done does not resend the daily report")
    return 0


if __name__ == "__main__":
    sys.exit(main())
