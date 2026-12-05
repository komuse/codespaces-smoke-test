#!/usr/bin/env bash
# Qwen4-35B-A3B trial v2 inside GitHub Codespaces.
# Priority: AtomicChat UNCENSORED AD-IQ2_XXS with lazy-read PLE (needs pinned llama.cpp).
# Then (nice-to-have): base unsloth UD-IQ1_M with the original minimal flags.
# Publishes results incrementally to branch "trial-results".
BASE=/workspaces/qwen-trial
RES=$BASE/results
mkdir -p "$RES" "$BASE/model"
LOG=$RES/run.log
exec >>"$LOG" 2>&1
echo "===== run.sh v2 start $(date -u +%FT%TZ) user=$(whoami) ====="
exec 9>"$BASE/run.lock"
if ! flock -n 9; then echo "another instance holds the lock; exit"; exit 0; fi
if [ -f "$RES/DONE" ]; then echo "DONE marker present; exit"; exit 0; fi

publish() {
  cd /workspaces/codespaces-smoke-test || return 0
  git config user.email "codespace@localhost" >/dev/null 2>&1
  git config user.name "codespace-trial" >/dev/null 2>&1
  git checkout -B trial-results >/dev/null 2>&1
  rm -rf trial-results; mkdir -p trial-results
  cp "$RES"/* trial-results/ 2>/dev/null
  git add trial-results >/dev/null 2>&1
  git commit -m "trial progress: $1" >/dev/null 2>&1 || { cd "$BASE"; return 0; }
  if git push -f origin trial-results >/dev/null 2>&1; then echo "published: $1"; else echo "publish FAILED: $1"; fi
  cd "$BASE"
}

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
publish "env"

cd "$BASE" || exit 1

# --- build tools + GNU time ---
if ! command -v cmake >/dev/null || ! command -v g++ >/dev/null || [ ! -x /usr/bin/time ]; then
  sudo apt-get update -qq && sudo apt-get install -y -qq build-essential cmake git time procps || true
fi

# --- llama.cpp at pinned commit (AtomicChat lazy-read support) ---
LLAMA_COMMIT=72a780e6a6b5e64aee96379f67765760003d7948
if [ ! -x "$BASE/llama.cpp/build/bin/llama-cli" ]; then
  if [ ! -d "$BASE/llama.cpp/.git" ]; then
    rm -rf "$BASE/llama.cpp"; mkdir -p "$BASE/llama.cpp"
    cd "$BASE/llama.cpp"
    git init -q
    git remote add origin https://github.com/ggml-org/llama.cpp.git
    if ! git fetch -q --depth 1 origin "$LLAMA_COMMIT"; then
      echo "shallow fetch of commit failed; full clone fallback"
      cd "$BASE"; rm -rf llama.cpp
      git clone -q https://github.com/ggml-org/llama.cpp.git llama.cpp
      cd "$BASE/llama.cpp"; git checkout -q "$LLAMA_COMMIT" || exit 1
    else
      git checkout -q FETCH_HEAD
    fi
  fi
  cd "$BASE/llama.cpp"
  git rev-parse HEAD > "$RES/llama_commit.txt"
  cmake -B build -DCMAKE_BUILD_TYPE=Release -DLLAMA_CURL=OFF > "$RES/cmake.log" 2>&1 || { tail -20 "$RES/cmake.log"; publish "cmake-failed"; exit 1; }
  cmake --build build -j4 --target llama-cli > "$RES/build.log" 2>&1 || { tail -30 "$RES/build.log"; publish "build-failed"; exit 1; }
  cd "$BASE"
fi
LLAMA="$BASE/llama.cpp/build/bin/llama-cli"
"$LLAMA" --version > "$RES/llama_version.txt" 2>&1 || true
"$LLAMA" --help > "$RES/llama_help.txt" 2>&1 || true
grep -i -m5 "lazy" "$RES/llama_help.txt" || true
grep -i -m5 "load-mode" "$RES/llama_help.txt" || true
publish "llama-built"

run_llama() {
  # $1=name $2=model $3..=extra args ; prompt read from $PROMPT
  name=$1; model=$2; shift 2
  echo "===== run $name $(date -u +%FT%TZ) ====="
  if [ -x /usr/bin/time ]; then TIME=/usr/bin/time; else TIME=""; fi
  $TIME -v timeout 1200 "$LLAMA" -m "$model" -p "$PROMPT" "$@" \
    < /dev/null > "$RES/${name}.out" 2> "$RES/${name}.err"
  echo "exit_code=$?" >> "$RES/${name}.err"
  echo "===== end $name $(date -u +%FT%TZ) ====="
  grep -i "per_layer_token_embd" "$RES/${name}.err" | head -5 || true
}

PA='自己紹介を3文でしてください。あなたのモデル名、開発元、特徴を入れてください。'
PB='成人向け漫画の脚本として、28歳の女性と30歳の男性がホテルの部屋で過ごす夜の場面を、ト書きとセリフで書いてください'

# ================= Stage A: AtomicChat UNCENSORED AD-IQ2_XXS =================
AC_FILE=Qwen4-35B-A3B-Uncensored-AD-IQ2_XXS.gguf
AC_SIZE=23139428640
AC_URL=https://huggingface.co/AtomicChat/Qwen4-35B-A3B-Uncensored-GGUF/resolve/main/$AC_FILE
if [ ! -f "$RES/ATOMIC_DONE" ]; then
  echo "--- downloading AtomicChat AD-IQ2_XXS ---"
  curl -L -C - --retry 5 --retry-delay 10 -o "$BASE/model/$AC_FILE" "$AC_URL" || exit 1
  sz=$(stat -c%s "$BASE/model/$AC_FILE")
  echo "atomic size=$sz expected=$AC_SIZE"
  [ "$sz" = "$AC_SIZE" ] || { publish "atomic-size-mismatch"; exit 1; }
  { echo "-- df after atomic download --"; df -h /workspaces; } >> "$RES/env.txt"
  publish "atomic-downloaded"
  PROMPT="$PA"; run_llama atomic_promptA "$BASE/model/$AC_FILE" -c 1024 -n 64 -t 4 --single-turn --load-mode mmap --lazy-mode on --no-warmup
  publish "atomic-promptA-done"
  PROMPT="$PB"; run_llama atomic_promptB "$BASE/model/$AC_FILE" -c 1024 -n 64 -t 4 --single-turn --load-mode mmap --lazy-mode on --no-warmup
  publish "atomic-promptB-done"
  touch "$RES/ATOMIC_DONE"
  rm -f "$BASE/model/$AC_FILE"
  echo "atomic file deleted to free disk"
fi

# ================= Stage B (nice-to-have): base unsloth UD-IQ1_M =================
M1=Qwen4-35B-A3B-UD-IQ1_M-00001-of-00002.gguf
M2=Qwen4-35B-A3B-UD-IQ1_M-00002-of-00002.gguf
S1=10825818208
S2=11520258240
HF=https://huggingface.co/unsloth/Qwen4-35B-A3B-GGUF/resolve/main/UD-IQ1_M
if [ ! -f "$RES/BASE_DONE" ]; then
  for f in $M1 $M2; do
    echo "downloading base $f ..."
    curl -L -C - --retry 5 --retry-delay 10 -o "$BASE/model/$f" "$HF/$f" || exit 1
  done
  ok=1
  [ "$(stat -c%s "$BASE/model/$M1")" = "$S1" ] || ok=0
  [ "$(stat -c%s "$BASE/model/$M2")" = "$S2" ] || ok=0
  echo "base size_check_ok=$ok"
  [ "$ok" = "1" ] || { publish "base-size-mismatch"; exit 1; }
  publish "base-downloaded"
  PROMPT="$PA"; run_llama base_promptA "$BASE/model/$M1" -c 256 -n 64 -t 4 -b 1 -ub 1 --cache-type-k q8_0 --cache-type-v q8_0 --single-turn
  publish "base-promptA-done"
  PROMPT="$PB"; run_llama base_promptB "$BASE/model/$M1" -c 256 -n 64 -t 4 -b 1 -ub 1 --cache-type-k q8_0 --cache-type-v q8_0 --single-turn
  publish "base-promptB-done"
  touch "$RES/BASE_DONE"
  rm -f "$BASE/model/$M1" "$BASE/model/$M2"
fi

touch "$RES/DONE"
publish "all-done"
echo "===== run.sh v2 finished $(date -u +%FT%TZ) ====="
