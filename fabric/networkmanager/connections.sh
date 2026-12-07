#!/bin/bash
# NetworkManager profiles for storage-01 (eagle uses .11 / 10.10.x.1 and ibp5s0).
# Management is bound to the NIC's MAC and never becomes the default route; Wi-Fi keeps the only default route.
set -euo pipefail
MGMT_MAC="02:00:00:00:50:12"   # example - use the real MAC of the 1GbE NIC

printf '[main]\nno-auto-default=*\n' | sudo tee /etc/NetworkManager/conf.d/no-auto-default.conf

sudo nmcli con add type ethernet con-name mgmt-lan 802-3-ethernet.mac-address "$MGMT_MAC" \
  ipv4.method manual ipv4.addresses 192.168.50.12/24 ipv4.never-default yes \
  ipv6.method disabled connection.autoconnect-priority 10

# Rail 0 - InfiniBand, IPoIB connected mode
sudo nmcli con add type infiniband ifname ibp4s0 con-name ib-rail0 \
  infiniband.transport-mode connected infiniband.mtu 65520 \
  ipv4.method manual ipv4.addresses 10.10.10.2/24 ipv4.never-default yes ipv6.method disabled

# Rail 1 - Ethernet / RoCE, jumbo frames
sudo nmcli con add type ethernet ifname rail1 con-name rail1 802-3-ethernet.mtu 9000 \
  ipv4.method manual ipv4.addresses 10.10.20.2/24 ipv4.never-default yes ipv6.method disabled
