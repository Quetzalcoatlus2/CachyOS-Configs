#!/bin/bash
# Fail the service when snapper cannot create the snapshot; otherwise the timer
# reports a successful backup even though nothing was saved.
set -euo pipefail

snapper -c root create --type single --description "Weekly Automated Backup" --cleanup-algorithm number
