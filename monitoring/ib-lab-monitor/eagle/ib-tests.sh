#!/usr/bin/env bash
# Runs the IB/RDMA/IPoIB test suite against storage-01 and writes Prometheus
# metrics to $OUT_DIR/ib_tests.prom. Run by ib-tests.timer.
set -u

CONF=/etc/default/ib-tests
[ -r "$CONF" ] && . "$CONF"

DEV=${IB_DEV:-ibp5s0}             # local RDMA device (ibstat -l)
PEER=${PEER_IP:-10.10.10.2}       # storage-01 IPoIB address
OUT_DIR=${OUT_DIR:-/var/lib/ib-tests}
PORT_BW=${PORT_BW:-18515}
PORT_BIBW=${PORT_BIBW:-18516}
PORT_LAT=${PORT_LAT:-18517}

mkdir -p "$OUT_DIR"
TMP=$(mktemp "$OUT_DIR/.ib_tests.XXXXXX")
L="dev=\"$DEV\",peer=\"$PEER\""

emit() { echo "$1" >> "$TMP"; }
ok()   { emit "ib_test_success{$L,test=\"$1\"} $2"; }

# ---- link state (ibstat) ----
RATE=$(ibstat "$DEV" 1 2>/dev/null | awk '/Rate:/ {print $2; exit}')
STATE=$(ibstat "$DEV" 1 2>/dev/null | awk '/State:/ {print $2; exit}')
emit "# HELP ib_port_rate_gbps Negotiated InfiniBand link rate (port 1)."
emit "# TYPE ib_port_rate_gbps gauge"
[ -n "$RATE" ] && emit "ib_port_rate_gbps{$L} $RATE"
emit "# HELP ib_port_active 1 if port 1 state is Active."
emit "# TYPE ib_port_active gauge"
[ "$STATE" = "Active" ] && emit "ib_port_active{$L} 1" || emit "ib_port_active{$L} 0"

emit "# HELP ib_test_success 1 if the test ran and was parsed, 0 if it failed."
emit "# TYPE ib_test_success gauge"

# ---- RDMA write bandwidth, one direction ----
emit "# HELP ib_rdma_write_bw_gbps RDMA write average bandwidth (bi = both directions summed)."
emit "# TYPE ib_rdma_write_bw_gbps gauge"
BW=$(timeout 60 ib_write_bw -d "$DEV" -p "$PORT_BW" --report_gbits "$PEER" 2>/dev/null \
     | awk '$1 ~ /^[0-9]+$/ && NF >= 5 {print $4; exit}')
if [ -n "$BW" ]; then emit "ib_rdma_write_bw_gbps{$L,direction=\"uni\"} $BW"; ok bw 1; else ok bw 0; fi
sleep 3

# ---- RDMA write bandwidth, both directions ----
BIBW=$(timeout 60 ib_write_bw -d "$DEV" -p "$PORT_BIBW" --report_gbits -b "$PEER" 2>/dev/null \
       | awk '$1 ~ /^[0-9]+$/ && NF >= 5 {print $4; exit}')
if [ -n "$BIBW" ]; then emit "ib_rdma_write_bw_gbps{$L,direction=\"bi\"} $BIBW"; ok bibw 1; else ok bibw 0; fi
sleep 3

# ---- RDMA write latency (one-way, 2-byte messages) ----
emit "# HELP ib_rdma_write_lat_usec RDMA write one-way latency in microseconds."
emit "# TYPE ib_rdma_write_lat_usec gauge"
LAT=$(timeout 60 ib_write_lat -d "$DEV" -p "$PORT_LAT" "$PEER" 2>/dev/null \
      | awk '$1 ~ /^[0-9]+$/ && NF >= 9 {print $3, $5, $6, $8; exit}')
if [ -n "$LAT" ]; then
  read -r LMIN LTYP LAVG LP99 <<< "$LAT"
  emit "ib_rdma_write_lat_usec{$L,stat=\"min\"} $LMIN"
  emit "ib_rdma_write_lat_usec{$L,stat=\"typical\"} $LTYP"
  emit "ib_rdma_write_lat_usec{$L,stat=\"avg\"} $LAVG"
  emit "ib_rdma_write_lat_usec{$L,stat=\"p99\"} $LP99"
  ok lat 1
else
  ok lat 0
fi
sleep 3

# ---- TCP over IPoIB (iperf3, 4 streams, 10 s) ----
emit "# HELP ipoib_tcp_bw_gbps iperf3 TCP throughput over IPoIB (received)."
emit "# TYPE ipoib_tcp_bw_gbps gauge"
emit "# HELP ipoib_tcp_retransmits iperf3 TCP retransmits during the run."
emit "# TYPE ipoib_tcp_retransmits gauge"
IPERF=$(timeout 40 iperf3 -c "$PEER" -P 4 -t 10 -J 2>/dev/null | python3 -c '
import json, sys
try:
    d = json.load(sys.stdin)["end"]
    print(d["sum_received"]["bits_per_second"] / 1e9, d["sum_sent"].get("retransmits", 0))
except Exception:
    pass')
if [ -n "$IPERF" ]; then
  read -r TBW TRETR <<< "$IPERF"
  emit "ipoib_tcp_bw_gbps{$L} $TBW"
  emit "ipoib_tcp_retransmits{$L} $TRETR"
  ok iperf3 1
else
  ok iperf3 0
fi

# ---- ICMP round trip over IPoIB ----
emit "# HELP ipoib_ping_rtt_ms Average ping round trip over IPoIB (20 packets)."
emit "# TYPE ipoib_ping_rtt_ms gauge"
RTT=$(ping -c 20 -i 0.2 -q "$PEER" 2>/dev/null | awk -F'/' '/^rtt/ {print $5}')
if [ -n "$RTT" ]; then emit "ipoib_ping_rtt_ms{$L} $RTT"; ok ping 1; else ok ping 0; fi

emit "# HELP ib_tests_last_run_timestamp_seconds Unix time the test run finished."
emit "# TYPE ib_tests_last_run_timestamp_seconds gauge"
emit "ib_tests_last_run_timestamp_seconds{$L} $(date +%s)"

chmod 644 "$TMP"
mv "$TMP" "$OUT_DIR/ib_tests.prom"
