#!/bin/sh
# Rebuild all 45 battctl kernel module variants (requires aarch64-linux-gnu-gcc)
set -e
OUT="${1:-./bin}"
mkdir -p "$OUT"
for top in d 0 1 2 3 4 5 6 7; do
  if [ "$top" = d ]; then T=-1; else T=$top; fi
  for cut in 0 50 100 150 200; do
    aarch64-linux-gnu-gcc -c -O2 -nostdlib -ffreestanding -fno-builtin \
      -fno-stack-protector -fno-pic -fno-asynchronous-unwind-tables -fno-unwind-tables \
      -fno-tree-loop-distribute-patterns -fno-jump-tables -mno-outline-atomics -fno-common \
      -DTOP_STAGE=$T -DCUT_DELTA=$cut battctl.c -o "$OUT/k_${top}_${cut}.o"
  done
done
echo "built 45 variants into $OUT"
