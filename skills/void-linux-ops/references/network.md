# Networking on Void Linux

## WiFi client: iwd + dhcpcd

Symptom: `iwgtk`/iwd associates (L2 up) but the interface never gets IPv4.

Cause: the `dhcpcd` runit service is not enabled. iwd only handles 802.11
association; DHCP comes from dhcpcd. An ad-hoc `dhcpcd <iface>` does not survive
reboot and does not cover new networks.

```sh
sudo pkill -x dhcpcd
sudo ln -s /etc/sv/dhcpcd /var/service/
sleep 4
sudo sv status dhcpcd           # run: dhcpcd: [manager] [ip4] [ip6]
sudo dhcpcd -T wlan0            # test mode: shows the lease without applying
```

`/etc/sv/dhcpcd/run` uses `dhcpcd -B -M` (master mode: watches all interfaces).
Never replace `-M` with a fixed interface. iwd default (`EnableNetworkConfiguration=false`)
means DHCP is always dhcpcd's job. Do not run wpa_supplicant and iwd on the same
interface simultaneously.

## WiFi AP (hostapd, bridge mode)

- The runit service name is whatever the host chose (e.g. `ap-wifi`), not
  necessarily `hostapd`.
- Bridge to `br0` — no local dnsmasq, LAN DHCP serves clients.
- **The WiFi interface must be added to the bridge**: `bridge=br0` in hostapd.conf
  does NOT add it. Without `ip link set <if> master br0` clients associate but
  get no IP. Make the run script do it (waiting for `br0` first).
- Interface names change on replug — resolve by MAC in the run script and rewrite
  only the `interface=` line.
- Idle-client deauth: hostapd's default `ap_max_inactivity=300` (5 min) drops
  sleeping phones, which looks like "the AP keeps falling". Set `3600`. Read
  hostapd's own client events in `/var/log/socklog/daemon/current` (tag `hostapd`)
  before blaming the driver.
- 5 GHz channels: `ieee80211ac=1`, `vht_oper_chwidth=1`; channel 149 needs
  `ht_capab=[HT40+]` (plus sign). Enable HT/VHT only when the user asks.
- Read the ACTIVE config: `/etc/hostapd/hostapd.conf` is often not the file in
  use and is usually root-only (`sudo bash -c 'cat <path>'`, or check the
  `Configuration file:` line in `hostapd -dd`). `hostapd_cli` needs root too.
- Config changes apply with `sudo sv restart <ap-svc>`; validate with
  `iw dev <if> info` (width) and `station dump` (tx bitrate).
- **Never associate the host's own WiFi client to its own AP**: with the AP in the
  LAN bridge you create a L2 loop that flaps the network for every client.
- WEXT warning in dmesg (`uses wireless extensions...`) is a kernel `pr_warn_once`
  from a userland app touching ioctls (name truncated to 15 chars); it is not the
  AP. Check `grep CONFIG_CFG80211_WEXT /boot/config-$(uname -r)`.
- Do not test AP throughput from the AP host; use an external client or
  `station dump`. The Void `speedtest`/`speedtest-cli` packages are the Python
  wrapper with false numbers — use the official Ookla binary with a clean env
  (`env -i HOME=... PATH=/usr/bin:/bin ... speedtest`).

## WiFi drivers

- `lsusb` / `ethtool -i` lie: the `0bda:b812` dongle reports "RTL88x2bu" while the
  driver in use is mainline `rtw88_8822bu` — prove with
  `readlink -f /sys/class/net/<if>/device/driver`.
- **Never load an out-of-tree `88x2bu`/`rtl88x2bu` while `rtw88_8822bu` is bound**
  to the same device: they fight and hang the machine. Keep
  `/etc/modprobe.d/88x2bu.conf` (`blacklist 88x2bu`, `blacklist rtl88x2bu`).
- The out-of-tree `88x2bu` emits a malformed RSN IE when `ht_capab=` is set —
  clients see the SSID but cannot authenticate. Diagnose with
  `wpa_supplicant -i <if> -c <conf> -dd` and look for
  `wpa_parse_wpa_ie_rsn: malformed ie`.
- The Void `rtl8822bu-dkms` template does not build on 6.18+; use
  `morrownr/88x2bu-20210702`.
- Intel iwlwifi self-managed regulatory domain blocks 5 GHz AP (NO-IR) — falls
  back to 2.4 GHz.

## DNS / DHCP details

- dhcpcd runs as a manager; `dhcpcd -T <iface>` tests without changing state.
- On cloud images, `files/dhcpcd` uses `-w` so DHCP completes before
  network-online and the metadata route exists.

## SSH authentication policy across nodes

Two independent gates: a password hash in `/etc/shadow` AND sshd offering
`password`. Audit what sshd OFFERS, not what a file says:

```sh
ssh -v -o BatchMode=yes -o PreferredAuthentications=password \
  -o PubkeyAuthentication=no -o ConnectTimeout=8 <user>@<ip> true 2>&1 \
  | grep 'Authentications that can continue'
sudo sshd -T | grep -Ei 'passwordauth|permitrootlogin|kbdinteractive'
```

- **First value wins and drop-ins come first**: `Include /etc/ssh/sshd_config.d/*.conf`
  is line 1; sshd uses the first occurrence per parameter. Editing only
  `sshd_config` changes nothing if any `sshd_config.d/*.conf` drop-in
  says otherwise. All of them must agree.
- Cloud-init rewrites `50-cloud-init.conf` on boot while `ssh_pwauth` is in the
  user-data — change the source, not the generated file.
- `passwd -S <user>` → `P` only means a hash exists, not that password login is
  allowed.
- Restart sshd with `sv restart sshd` on Void nodes (runit). Never restart sshd
  without having logged in by key in THIS session. `PermitRootLogin
  prohibit-password` is only safe with a tested `/root/.ssh/authorized_keys`.
- Backup all touching files (`/etc/ssh/backup-$(date +%Y%m%d-%H%M%S)`), verify
  with `sshd -t`, then restart; prove parity with `sshd -T` plus `sha256sum` of the
  files on every node.

## Bridge / interface quick checks

```sh
ip -br addr
bridge link show
readlink -f /sys/class/net/<if>/device/driver
```
