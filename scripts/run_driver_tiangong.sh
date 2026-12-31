#!/bin/bash
# driver_runtime 使用 MuJoCo 仿真组件，可在 x86_64 PC 和 K3 上编译和运行。
# 跨机仿真时，在 PC 端执行此脚本；板卡端运行 run_control_tiangong.sh + run_hmi_tiangong.sh。
: "${SDK_ROOT:=$(cd "$(dirname "$(readlink -f "$0")")/../../.." && pwd)}"
if ! command -v driver_runtime &>/dev/null; then
    echo "[run_driver_tiangong] driver_runtime 未找到，请先编译 simulation/mujoco 和 humanoid_common。" >&2
    exit 1
fi
exec driver_runtime "$SDK_ROOT/application/native/humanoid_tiangong/config/tiangong.yaml"
