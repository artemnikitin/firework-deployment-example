#!/bin/bash
set -euo pipefail
install -d -m 755 /etc/firework
echo '${settings_b64}' | base64 -d > /etc/firework/sandbox-bootstrap.json
systemctl enable --now firework-sandbox-bootstrap
