#!/bin/bash
# Copyright (C) 2026 SpacemiT (Hangzhou) Technology Co. Ltd.
# SPDX-License-Identifier: Apache-2.0
# Attach a terminal to the running Tiangong operator service.
CONNECTION="${XDG_STATE_HOME:-$HOME/.local/state}/humanoid-operator/tiangong/connection.json"
exec hmi_tui --connection "$CONNECTION" "$@"
