#!/bin/bash
# Called with non-secret deployment settings in /etc/firework/sandbox-bootstrap.json.
set -euo pipefail
umask 077
cfg=/etc/firework/sandbox-bootstrap.json
read_setting() { jq -er ".$1" "$cfg"; }
test -c /dev/kvm
provider=$(read_setting provider)
if [[ "$provider" == aws ]]; then
    [[ "$(uname -r)" == 6.1.* ]]
    # Match the exact Terraform EBS volume ID on Nitro, independent of NVMe order.
    device="/dev/disk/by-id/nvme-Amazon_Elastic_Block_Store_$(read_setting volume_id | tr -d '-')"
    get_secret() { aws secretsmanager get-secret-value --region "$(read_setting region)" --secret-id "$1" --query SecretString --output text; }
else
    device=/dev/disk/by-id/google-firework-workspaces
    get_secret() { gcloud secrets versions access latest --project="$(read_setting project)" --secret="$1"; }
fi
for ((i=0; i<120; i++)); do
    [[ -b "$device" ]] && break
    sleep 1
done
test -b "$device"
mount_path=/srv/sandbox
mkdir -p "$mount_path"
if blkid -p "$device" >/dev/null; then
    :
else
    test "$?" -eq 2
    # Format only the dedicated blank device. Reject signatures, partitions
    # and failed probes before writing to it.
    signatures=$(wipefs -n --noheadings -o TYPE "$device")
    test -z "$signatures"
    test "$(lsblk -nr -o TYPE "$device")" = disk
    mkfs.ext4 -L firework-sandbox "$device"
fi
test "$(blkid -s TYPE -o value "$device")" = ext4
test "$(blkid -s LABEL -o value "$device")" = firework-sandbox
uuid=$(blkid -s UUID -o value "$device")
if ! grep -Fqx "UUID=$uuid $mount_path ext4 defaults,nofail 0 2" /etc/fstab; then
    if grep -Eq "[[:space:]]${mount_path}[[:space:]]" /etc/fstab; then exit 1; fi
    echo "UUID=$uuid $mount_path ext4 defaults,nofail 0 2" >> /etc/fstab
    systemctl daemon-reload
fi
mountpoint -q "$mount_path" || mount "$mount_path"
test "$(findmnt -n -M "$mount_path" -o UUID)" = "$uuid"
install -d -o root -g sandbox-api -m 2770 "$mount_path/state"
install -d -o root -g root -m 0700 "$mount_path/jails" "$mount_path/workspaces"
jq --arg uuid "$uuid" '.config + {volume_uuid:$uuid}' "$cfg" >/etc/firework/sandbox.json.tmp
chgrp sandbox-api /etc/firework/sandbox.json.tmp
chmod 640 /etc/firework/sandbox.json.tmp
mv /etc/firework/sandbox.json.tmp /etc/firework/sandbox.json
get_secret "$(read_setting token_secret)" >/etc/firework/sandbox-token.tmp
get_secret "$(read_setting tls_secret)" >/etc/firework/sandbox-tls.tmp
jq -er .certificate /etc/firework/sandbox-tls.tmp >/etc/firework/sandbox.crt.tmp
jq -er .private_key /etc/firework/sandbox-tls.tmp >/etc/firework/sandbox.key.tmp
rm -- /etc/firework/sandbox-tls.tmp
for file in sandbox-token sandbox.crt sandbox.key; do
    chgrp sandbox-api "/etc/firework/$file.tmp"
    chmod 640 "/etc/firework/$file.tmp"
    mv "/etc/firework/$file.tmp" "/etc/firework/$file"
done
test -s /etc/firework/sandbox-token
uname -a > /var/log/firework-sandbox-host
systemctl daemon-reload
systemctl enable --now firework-sandbox-supervisor firework-sandbox-api
