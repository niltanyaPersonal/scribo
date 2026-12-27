#!/bin/bash
# Publica un resumen del registro en la rama ci-log-<trabajo>, sin historial.
set -e
job=$1; status=$2; log=$3
dir=$(mktemp -d)
{
  echo "commit: $GITHUB_SHA"; echo "resultado: $status"
  echo "=== versiones"; head -8 "$log" 2>/dev/null || true
  echo "=== errores"; grep -E "(error|fatal error):|Fatal error|crashed" "$log" 2>/dev/null | sort -u | head -300 || true
  echo "=== diagnóstico"; grep -E "^DIAG" "$log" 2>/dev/null || true
  echo "=== avisos"; grep -E "warning:" "$log" 2>/dev/null | sort -u | head -150 || true
  echo "=== pruebas"; grep -E "Test Case.*(passed|failed|skipped)|Executed|\*\*" "$log" 2>/dev/null || true
  echo "=== final"; tail -120 "$log" 2>/dev/null || true
} > "$dir/log.txt"
cp /tmp/scribo-shots/*.png /tmp/scribo-shots/*.caf "$dir/" 2>/dev/null || true
cd "$dir"
git init -q -b "ci-log-$job"
git add .
git -c user.name=ci -c user.email=ci@users.noreply.github.com commit -q -m "$job: $status"
git push -qf "https://x-access-token:${GH_TOKEN}@github.com/${GITHUB_REPOSITORY}.git" "ci-log-$job"
