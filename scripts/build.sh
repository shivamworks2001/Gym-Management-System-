#!/usr/bin/env bash
set -euo pipefail

project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
dist_root="$project_root/dist"

rm -rf "$dist_root"
mkdir -p "$dist_root/server" "$dist_root/.openai"
cp "$project_root/worker/platform-plans-ui.js" "$dist_root/server/platform-plans-ui.js"
cp "$project_root/worker/platform-leads-ui.js" "$dist_root/server/platform-leads-ui.js"
cp "$project_root/worker/platform-auth.js" "$dist_root/server/platform-auth.js"
cp "$project_root/worker/index.js" "$dist_root/server/index.js"
cp "$project_root/worker/gym-access.js" "$dist_root/server/gym-access.js"
cp "$project_root/worker/landing-theme.js" "$dist_root/server/landing-theme.js"
cp "$project_root/worker/landing.js" "$dist_root/server/landing.js"
cp "$project_root/worker/password-onboarding.js" "$dist_root/server/password-onboarding.js"
cp "$project_root/worker/core-api.js" "$dist_root/server/core-api.js"
cp "$project_root/worker/equipment-api.js" "$dist_root/server/equipment-api.js"
cp "$project_root/worker/equipment-ui.js" "$dist_root/server/equipment-ui.js"
cp "$project_root/worker/inquiry-api.js" "$dist_root/server/inquiry-api.js"
cp "$project_root/worker/inquiry-ui.js" "$dist_root/server/inquiry-ui.js"
cp "$project_root/worker/staff-api.js" "$dist_root/server/staff-api.js"
cp "$project_root/worker/staff-ui.js" "$dist_root/server/staff-ui.js"
cp "$project_root/worker/insights-api.js" "$dist_root/server/insights-api.js"
cp "$project_root/worker/insights-ui.js" "$dist_root/server/insights-ui.js"
cp "$project_root/worker/core-page.js" "$dist_root/server/core-page.js"
cp "$project_root/.openai/hosting.json" "$dist_root/.openai/hosting.json"

echo "Built $dist_root"
