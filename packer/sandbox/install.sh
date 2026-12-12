#!/bin/bash
set -euo pipefail
test "$(uname -m)" = x86_64
echo '38d9d7a4096e95df6d236c6372e5b8f8928892503517cb723187c31cc418bc74  /var/lib/images/vmlinux-5.10' | sha256sum -c
test -x /usr/bin/jailer
if command -v dnf >/dev/null; then
    sudo dnf install -y nftables python3.11 python3.11-pip
    py=python3.11
else
    sudo apt-get install -y nftables python3-venv
    py=python3
fi
sudo mv /tmp/sandbox /opt/firework-sandbox
sudo chown -R root:root /opt/firework-sandbox
sudo "$py" -m venv /opt/firework-sandbox/venv
sudo /opt/firework-sandbox/venv/bin/pip install -r /opt/firework-sandbox/requirements.txt
sudo install -m 755 /tmp/bootstrap-sandbox /usr/local/sbin/firework-sandbox-bootstrap
sudo useradd --system --home-dir /var/lib/firework-sandbox-api --create-home --shell /sbin/nologin sandbox-api
sudo tee /etc/systemd/system/firework-sandbox-bootstrap.service >/dev/null <<'UNIT'
[Unit]
After=network-online.target
Wants=network-online.target
StartLimitIntervalSec=0
[Service]
Type=oneshot
ExecStart=/usr/local/sbin/firework-sandbox-bootstrap
Restart=on-failure
RestartSec=15
[Install]
WantedBy=multi-user.target
UNIT
sudo tee /etc/systemd/system/firework-sandbox-supervisor.service >/dev/null <<'UNIT'
[Unit]
After=network-online.target
RequiresMountsFor=/srv/sandbox
ConditionPathExists=/etc/firework/sandbox.json
[Service]
WorkingDirectory=/opt/firework-sandbox
ExecStart=/opt/firework-sandbox/venv/bin/python supervisor.py
Restart=always
RestartSec=2
UMask=0007
[Install]
WantedBy=multi-user.target
UNIT
sudo tee /etc/systemd/system/firework-sandbox-api.service >/dev/null <<'UNIT'
[Unit]
After=network-online.target
RequiresMountsFor=/srv/sandbox
ConditionPathExists=/etc/firework/sandbox.json
[Service]
WorkingDirectory=/opt/firework-sandbox
Environment=HOME=/var/lib/firework-sandbox-api
User=sandbox-api
AmbientCapabilities=CAP_NET_BIND_SERVICE
NoNewPrivileges=yes
UMask=0007
ExecStart=/opt/firework-sandbox/venv/bin/gunicorn --workers 1 --threads 4 --bind 0.0.0.0:443 --certfile /etc/firework/sandbox.crt --keyfile /etc/firework/sandbox.key api:application()
Restart=always
RestartSec=2
[Install]
WantedBy=multi-user.target
UNIT
