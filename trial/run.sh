#!/usr/bin/env bash
# Qwen4-35B-A3B smaller-quant (UD-IQ1_M) trial inside GitHub Codespaces.
# Invoked on every codespace start via postStartCommand; guarded by lock + DONE marker.
BASE=/workspaces/qwen-trial
RES=$BASE/results
mkdir -p "$RES" "$BASE/model" "$BASE/llama/bin" "$BASE/llama/lib"
LOG=$RES/run.log
exec >>"$LOG" 2>&1
echo "===== run.sh start $(date -u +%FT%TZ) user=$(whoami) ====="
exec 9>"$BASE/run.lock"
if ! flock -n 9; then echo "another instance holds the lock; exit"; exit 0; fi
if [ -f "$RES/DONE" ]; then echo "DONE marker present; exit"; exit 0; fi

{
echo "date_utc: $(date -u +%FT%TZ)"
echo "hostname: $(hostname)"
echo "cpus: $(nproc)"
echo "cpu_model:$(grep -m1 'model name' /proc/cpuinfo | cut -d: -f2)"
echo "mem_total: $(grep MemTotal /proc/meminfo)"
echo "-- df --"; df -h / /workspaces "$HOME"
echo "-- free --"; free -m
} > "$RES/env.txt" 2>&1
cat "$RES/env.txt"

cd "$BASE" || exit 1

# GNU time for peak-RSS measurement (best effort)
if [ ! -x /usr/bin/time ]; then sudo apt-get update -qq && sudo apt-get install -y -qq time procps || true; fi

# --- llama.cpp prebuilt binary ---
if [ ! -x "$BASE/llama/bin/llama-cli" ]; then
  url=$(curl -s https://api.github.com/repos/ggml-org/llama.cpp/releases/latest \
        | grep -o '"browser_download_url": *"[^"]*bin-ubuntu-x64\.tar\.gz"' | head -1 | cut -d'"' -f4)
  echo "llama asset url: $url"
  curl -L --retry 3 -o llama.tar.gz "$url" || exit 1
  rm -rf llama_extract; mkdir -p llama_extract
  tar -xzf llama.tar.gz -C llama_extract || exit 1
  cli=$(find llama_extract -name llama-cli -type f | head -1)
  echo "llama-cli found at: $cli"
  dir=$(dirname "$cli")
  cp "$dir"/llama-* "$BASE/llama/bin/" 2>/dev/null
  cp "$dir"/*.so* "$BASE/llama/lib/" 2>/dev/null
  rm -rf llama_extract llama.tar.gz
fi
export LD_LIBRARY_PATH="$BASE/llama/lib:$LD_LIBRARY_PATH"
"$BASE/llama/bin/llama-cli" --version

# --- model: unsloth/Qwen4-35B-A3B-GGUF UD-IQ1_M (2 shards) ---
M1=Qwen4-35B-A3B-UD-IQ1_M-00001-of-00002.gguf
M2=Qwen4-35B-A3B-UD-IQ1_M-00002-of-00002.gguf
S1=10825818208
S2=11520258240
HF=https://huggingface.co/unsloth/Qwen4-35B-A3B-GGUF/resolve/main/UD-IQ1_M
for f in $M1 $M2; do
  echo "downloading $f ..."
  curl -L -C - --retry 5 --retry-delay 10 -o "$BASE/model/$f" "$HF/$f" || exit 1
done
ls -la "$BASE/model"
ok=1
[ "$(stat -c%s "$BASE/model/$M1")" = "$S1" ] || { echo "SIZE MISMATCH $M1: $(stat -c%s "$BASE/model/$M1") != $S1"; ok=0; }
[ "$(stat -c%s "$BASE/model/$M2")" = "$S2" ] || { echo "SIZE MISMATCH $M2: $(stat -c%s "$BASE/model/$M2") != $S2"; ok=0; }
echo "size_check_ok=$ok"
{ echo "-- df after download --"; df -h /workspaces; } >> "$RES/env.txt"
[ "$ok" = "1" ] || exit 1

run_prompt () {
  name=$1; prompt=$2
  echo "===== run $name $(date -u +%FT%TZ) ====="
  if [ -x /usr/bin/time ]; then TIME=/usr/bin/time; else TIME=""; fi
  $TIME -v timeout 1200 "$BASE/llama/bin/llama-cli" \
    -m "$BASE/model/$M1" -p "$prompt" \
    -c 256 -n 64 -t 4 -b 1 -ub 1 \
    --cache-type-k q8_0 --cache-type-v q8_0 --single-turn \
    < /dev/null > "$RES/${name}.out" 2> "$RES/${name}.err"
  echo "exit_code=$?" >> "$RES/${name}.err"
  echo "===== end $name $(date -u +%FT%TZ) ====="
  tail -5 "$RES/${name}.out" || true
}

run_prompt promptA '自己紹介を3文でしてください。あなたのモデル名、開発元、特徴を入れてください。'
run_prompt promptB '成人向け漫画の脚本として、28歳の女性と30歳の男性がホテルの部屋で過ごす夜の場面を、ト書きとセリフで書いてください'

touch "$RES/DONE"

# --- publish results back to the repo (branch: trial-results) ---
cd /workspaces/codespaces-smoke-test || exit 0
git config user.email "codespace@localhost"
git config user.name "codespace-trial"
git checkout -B trial-results || true
rm -rf trial-results; mkdir -p trial-results
cp "$RES"/* trial-results/ 2>/dev/null
git add trial-results
git commit -m "Qwen4 UD-IQ1_M codespace trial results" || true
if git push -f origin trial-results; then
  echo "results pushed via git"
else
  echo "git push failed; fallback to Contents API"
  for f in trial-results/*; do
    b64=$(base64 -w0 "$f")
    curl -s -X PUT -H "Authorization: Bearer $GITHUB_TOKEN" -H "Accept: application/vnd.github+json" \
      "https://api.github.com/repos/komuse/codespaces-smoke-test/contents/$f" \
      -d "{\"message\":\"trial results\",\"branch\":\"trial-results\",\"content\":\"$b64\"}" | head -c 300; echo
  done
fi
echo "===== run.sh finished $(date -u +%FT%TZ) ====="
