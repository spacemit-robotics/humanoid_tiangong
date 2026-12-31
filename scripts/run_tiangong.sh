#!/bin/bash
# Copyright (C) 2026 SpacemiT (Hangzhou) Technology Co. Ltd.
# SPDX-License-Identifier: Apache-2.0
# Start the Tiangong simulation runtimes and optional local TUI.
set -euo pipefail

usage() {
    echo "Usage: run_tiangong.sh --sim [--no-tui]"
    echo "在本机启动三个核心进程和 TUI；--no-tui 只启动核心进程。"
}

case "${1:-}" in
    --sim) ;;
    --real) echo "天工目前仅支持仿真，请使用 --sim。" >&2; exit 1 ;;
    --help|-h) usage; exit 0 ;;
    *) usage >&2; exit 1 ;;
esac
shift
TUI=yes
while (($#)); do
    case "$1" in
        --no-tui) TUI=no ;;
        *) usage >&2; exit 1 ;;
    esac
    shift
done

if [[ -z "${SDK_ROOT:-}" ]]; then
    SDK_ROOT=$(dirname "$(readlink -f "$0")")
    while [[ "$SDK_ROOT" != / && ! -f "$SDK_ROOT/build/envsetup.sh" ]]; do
        SDK_ROOT=$(dirname "$SDK_ROOT")
    done
fi
export SDK_ROOT
BIN="$SDK_ROOT/output/staging/bin"
export PATH="$BIN:$PATH"
for NAME in driver control hmi; do
    if [[ ! -x "$BIN/run_${NAME}_tiangong.sh" || ! -x "$BIN/${NAME}_runtime" ]]; then
        echo "缺少 $NAME 程序，请先编译 humanoid_common 和 humanoid_tiangong。" >&2
        exit 1
    fi
done
if [[ ! -x "$BIN/hmi_tui" ]]; then
    echo "缺少 hmi_tui，请先编译 humanoid_common。" >&2
    exit 1
fi
if [[ "$TUI" == yes && ( ! -t 0 || ! -t 1 ) ]]; then
    echo "TUI 需要交互终端；仅启动核心进程请加 --no-tui。" >&2
    exit 1
fi

STATE="${XDG_STATE_HOME:-$HOME/.local/state}/humanoid-operator/tiangong"
umask 077
mkdir -p "$STATE"
exec 9>"$STATE/launch.lock"
if ! flock -n 9; then
    echo "天工启动脚本已在运行，请连接现有 TUI 或先正常退出。" >&2
    exit 1
fi
# Process names are cut to 15 characters: control_sim2sim is control_sim2sim_runtime.
for PID in $(pgrep -x 'driver_main|driver_runtime|control_main|control_runtime|control_sim2sim|hmi_runtime' || true); do
    [[ -r "/proc/$PID/cmdline" ]] || continue
    mapfile -d '' -t PROCESS <"/proc/$PID/cmdline"
    if [[ "${PROCESS[1]:-}" == *humanoid_tiangong/* ]]; then
        echo "已有天工核心进程 $PID 运行，请先正常退出；不会终止已有进程。" >&2
        exit 1
    fi
done

export HUMANOID_LOG_DIRECTORY="${HUMANOID_LOG_DIRECTORY:-$SDK_ROOT/log/humanoid}"
mkdir -p "$HUMANOID_LOG_DIRECTORY"
LOG_DIR=$(mktemp -d "$HUMANOID_LOG_DIRECTORY/tiangong_launch_$(date +%Y%m%d_%H%M%S)_XXXXXXXX")
PIDS=()
NAMES=()
TUI_PID=""
signal_children() {
    local PID
    if [[ -n "$TUI_PID" ]]; then
        kill -s "$1" "$TUI_PID" 2>/dev/null || true
    fi
    for PID in "${PIDS[@]}"; do
        kill -s "$1" -- "-$PID" 2>/dev/null || true
    done
}
cleanup() {
    trap '' INT TERM HUP
    local SIGNAL ATTEMPT
    for SIGNAL in INT TERM; do
        signal_children "$SIGNAL"
        for ((ATTEMPT=0; ATTEMPT<30; ATTEMPT++)); do
            [[ -n "$(jobs -pr)" ]] || break
            sleep 0.1
        done
    done
    if [[ -n "$(jobs -pr)" ]]; then
        echo "本次进程停止超时，强制清理；日志：$LOG_DIR" >&2
        signal_children KILL
    fi
    wait 2>/dev/null || true
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP
start() {
    local NAME="$1"
    shift
    setsid "$@" 9>&- </dev/null >"$LOG_DIR/$NAME.log" 2>&1 &
    PIDS+=("$!")
    NAMES+=("$NAME")
}
check_children() {
    local INDEX
    for INDEX in "${!PIDS[@]}"; do
        if ! kill -0 "${PIDS[$INDEX]}" 2>/dev/null; then
            echo "${NAMES[$INDEX]} 已退出，日志：$LOG_DIR/${NAMES[$INDEX]}.log" >&2
            tail -n 15 "$LOG_DIR/${NAMES[$INDEX]}.log" >&2
            exit 1
        fi
    done
}

echo "启动天工仿真；日志：$LOG_DIR"
mkfifo "$LOG_DIR/control.ready"
exec 8<>"$LOG_DIR/control.ready"
start driver "$BIN/run_driver_tiangong.sh" 8>&-
# Reopen the writer: control's O_NONBLOCK must not affect the parent's reader.
start control env HUMANOID_STARTUP_READY_FD=8 "$BIN/run_control_tiangong.sh" 8>"$LOG_DIR/control.ready"
start hmi "$BIN/run_hmi_tiangong.sh" 8>&-
rm "$LOG_DIR/control.ready"  # Both ends are already open.
CONTROL_READY=no
DEADLINE=$((SECONDS + 60))
while :; do
    check_children
    # HMI online only proves that control is alive; ready means it has driver state.
    NOTICE=""
    IFS= read -r -t 0.02 -u 8 NOTICE || true
    [[ "$NOTICE" != ready ]] || CONTROL_READY=yes
    STATUS=$("$BIN/run_hmi_tui_tiangong.sh" --status 2>/dev/null || true)
    if [[ "$STATUS" == *"online=1"* && "$CONTROL_READY" == yes ]]; then break; fi
    if ((SECONDS >= DEADLINE)); then
        echo "启动超时，driver 数据或 HMI 尚未就绪。日志：$LOG_DIR" >&2
        exit 1
    fi
    sleep 0.2
done
exec 8>&-
echo "三个核心进程已就绪，当前为 POWER_OFF。"
sed -n '/^\[hmi\]/p' "$LOG_DIR/hmi.log"
echo "Ctrl+C 退出本次启动的全部进程；独立 TUI：run_hmi_tui_tiangong.sh"
if [[ "$TUI" == yes ]]; then
    "$BIN/run_hmi_tui_tiangong.sh" 9>&- <&0 &
    TUI_PID=$!
    while kill -0 "$TUI_PID" 2>/dev/null; do
        check_children
        sleep 0.2
    done
    wait "$TUI_PID"
else
    while :; do check_children; sleep 0.5; done
fi
