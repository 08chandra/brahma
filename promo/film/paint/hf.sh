#!/bin/zsh
# hf.sh OUTFILE MODEL [args...]  : creates one generation, waits, downloads the result, logs what it cost to run
out=$1; shift; log=${out%.*}.json; mkdir -p ${out:h}
higgsfield generate create "$@" --wait --wait-timeout 25m --wait-interval 4s --json > $log 2> ${out%.*}.err || { echo "FAIL $out: $(tail -2 ${out%.*}.err $log | tr '\n' ' ' | cut -c1-400)"; exit 1; }
url=$(python3 - "$log" <<'P'
import json,re,sys
t=open(sys.argv[1]).read()
u=[x for x in re.findall(r'https?://[^\s"\\\\]+',t) if re.search(r'\.(png|jpe?g|webp|mp4|mov)(\?|$)',x)]
r=[x for x in u if '/hf_' in x and not re.search(r'_min\.|thumb|preview',x)]
print((r or [''])[0])
P
)
[[ -z $url ]] && { echo "NOURL $out"; head -c 600 $log; exit 1; }
curl -sSL --max-time 180 -o $out "$url" && echo "OK $out $(stat -f %z $out)"
