#!/bin/sh
# Install the test client, timer and exporter on eagle. Run with sudo.
set -e
cd "$(dirname "$0")"
apt-get install -y perftest iperf3 infiniband-diags >/dev/null
install -m 755 ib-tests.sh /usr/local/bin/ib-tests.sh
install -m 755 ib-tests-exporter.py /usr/local/bin/ib-tests-exporter.py
[ -f /etc/default/ib-tests ] || install -m 644 ib-tests.default /etc/default/ib-tests
install -m 644 ib-tests.service ib-tests.timer ib-tests-exporter.service /etc/systemd/system/
mkdir -p /var/lib/ib-tests
systemctl daemon-reload
systemctl enable --now ib-tests-exporter.service ib-tests.timer
echo "Installed. First run now (takes about 40 s):"
systemctl start ib-tests.service
curl -s http://localhost:9105/metrics
