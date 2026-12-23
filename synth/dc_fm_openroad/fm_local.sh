# Source in a fresh, writable $out with FM_* and $flow already set.
cmd=(taskset -c "$OR_CPUS" fm_shell -work_path "$out/fmwork" -f "${FM_SCRIPT:-$flow/fm_equiv.tcl}")
if [[ -n ${GROQ_FM_LOCAL_IPV4:-} ]]; then
  # Opt in only on nodes whose own name resolves to a nonlocal address.
  # Project a corrected hostname in this process tree only.
  n=$(hostname)
  ip=$GROQ_FM_LOCAL_IPV4
  [[ $ip =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]
  [[ " $(hostname -I) " == *" $ip "* ]] || { echo "Address is not local" >&2; exit 1; }
  project_hosts() {
    awk -v ip="$ip" -v n="$n" 'BEGIN {print ip,n} {for(i=2;i<=NF;++i) if($i==n) next; print}' /etc/hosts
  }
  mkdir "$out/tmp"
  export TMPDIR="$out/tmp" TMP="$out/tmp" TEMP="$out/tmp"
  ns=(bwrap --ro-bind / / --dev /dev --proc /proc --bind "$out" "$out" --ro-bind-data 3 /etc/hosts)
  resolved=$("${ns[@]}" getent ahostsv4 "$n" 3< <(project_hosts) | awk 'NR==1{print $1}')
  test "$resolved" = "$ip"
  "${ns[@]}" "${cmd[@]}" 3< <(project_hosts) > fm.log 2>&1
else
  "${cmd[@]}" > fm.log 2>&1
fi
