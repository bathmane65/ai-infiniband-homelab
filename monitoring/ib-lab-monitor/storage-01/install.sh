#!/bin/sh
# Install the always-on test servers on storage-01. Run with sudo.
set -e
cd "$(dirname "$0")"
apt-get install -y perftest iperf3 >/dev/null
if [ ! -f /etc/default/ib-perftest ]; then
  printf 'IB_DEV=ibp4s0\nIB_IP=10.10.10.2\n' > /etc/default/ib-perftest
fi
install -m 644 ib-perftest-bw.service ib-perftest-bibw.service ib-perftest-lat.service \
  iperf3-ib.service /etc/systemd/system/
systemctl daemon-reload
systemctl enable --now ib-perftest-bw ib-perftest-bibw ib-perftest-lat iperf3-ib
systemctl --no-pager --lines=0 status ib-perftest-bw ib-perftest-bibw ib-perftest-lat iperf3-ib
