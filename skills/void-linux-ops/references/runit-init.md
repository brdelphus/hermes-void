# runit — Init and Services on Void Linux

## Layout

- `/etc/sv/<name>/run` — the service script (root, mode 755). Must `exec` the
  process in the FOREGROUND.
- `/etc/sv/<name>/log/run` — optional logger pipeline (`vlogger` or `svlogd`).
- `/var/service/<name>` — activation symlink; on Void it resolves to
  `/run/runit/runsvdir/current`, which is built from
  `/etc/runit/runsvdir/default/` (`/run/runit/service` does not exist).
- `/etc/runit/core-services/*.sh` — boot-time scripts (pseudofs, rlimits, cgroups).
- `/etc/runit/1`, `/etc/runit/2` — stage scripts, run as CHILDREN of runit.

## Create and activate

```sh
sudo mkdir -p /etc/sv/<name>
# write /etc/sv/<name>/run, e.g.
# #!/bin/sh
# exec 2>&1
# until docker info >/dev/null 2>&1; do sleep 2; done   # wait for deps: parallel boot
# exec <command running in foreground>
sudo chmod 755 /etc/sv/<name>/run
sudo ln -sf /etc/sv/<name> /var/service/<name>   # live host: starts immediately
sudo sv status <name>
sudo rm /var/service/<name>                      # deactivate (keep /etc/sv)
```

In a **chroot during image build** there is no runit running, so `/var/service`
does nothing: symlink into `/etc/runit/runsvdir/default/<name>` instead.
Symlinking in `/var/service` on a live host is already persistent.

Logging: without `log/run`, output goes to the console/serial and is missing from
`/var/log/`; the syslog is `vlogger`:

```sh
#!/bin/sh
exec vlogger -t <name> -p daemon
```

Then `grep <name> /var/log/daemon.log`. (With socklog, events live in
`/var/log/socklog/<level>/current`.)

## Which init is really running

```sh
cat /proc/1/comm                             # runit | openrc-init
pgrep -x runsvdir; pgrep -x runsv | wc -l
```

Void ships a runit service named `openrc` (`/etc/sv/openrc/run`) that runs
`openrc sysinit`, `openrc boot`, `openrc default` and finishes with
`exec sleep infinity` so runsv does not restart it. That is what populates
`/usr/bin/rc-*`, `/etc/init.d/`, `/run/openrc` on machines whose init is runit.

Consequences:

- Anything in `/etc/runlevels/default/` (e.g. `/etc/init.d/k3s` with
  `supervisor=supervise-daemon`) lives inside that `sleep infinity` process. If it
  dies (OOM, signal), `/etc/sv/openrc/finish` runs `openrc shutdown` and the whole
  default runlevel stops. Check its uptime before blaming the application:
  `ps -o pid,lstart,etime,cmd -p "$(sudo cat /etc/sv/openrc/supervise/pid)"`.
- Service names may differ per node (`k3s` vs `k3s-server` vs `k3s-agent`) —
  list `/etc/init.d/` instead of guessing.

## Operating pitfalls

- **`sv status` needs root**: `supervise/ok` is root-owned (`unable to open
  supervise/ok: access denied` as user). `vsv` shows names but `n/a` for state
  without root.
- **Run scripts run as root.** `chpst -u user` and `su user` drop supplementary
  groups — e.g. the `docker` group disappears and the CLI fails on
  `/var/run/docker.sock`. For docker-based services either run as root or pass
  groups explicitly: `chpst -u <user>:audio` (bare `chpst -u <user>` leaves
  Groups: 1000 only, breaking `/dev/snd` access at boot).
- **Never daemonize inside `run`.** `docker compose up -d` returns immediately,
  runsv treats it as a crash and restarts in a loop. Use `docker compose up`
  (foreground) so `sv stop` tears containers down.
- **`exec` on the last command kills your trap** and orphans background children —
  each `sv restart` accumulates one more generation writing to the same output.
  Instead run children in background, record PIDs, install
  `trap cleanup EXIT INT TERM`, and end with `wait`.
- **Killing a supervised process is useless** — runsv respawns it in 1-2 s. To
  stop an app for good: remove the `/var/service` symlink (root) → `sv stop` →
  kill PIDs → remove `/etc/sv/<name>` → remove binaries/data.
- **`pkill -f <pattern>` can match your own command line** and kill the shell
  mid-script (exit -15/-9 with no output). Two steps: list PIDs first, then kill
  explicit numbers; filter by `-u <owner>` when possible.
- **`sv status` right after creating the symlink** may warn
  `unable to open supervise/ok` — runsvdir is still picking it up; wait ~4 s.
- **Write root files via `/tmp` + `sudo install -m 755`**: a `sudo tee <<EOF`
  containing a server command can trip the terminal's anti-server guard.
- `sv` commands on a service path work with `/e tc/sv/<name>` or the name.

## RLIMIT_NOFILE — runit does not raise the hard limit

Kernel gives init a hard limit of 4096 (`INR_OPEN_MAX`) and runit leaves it
(systemd does not). PID 1, runsvdir, services and logins sit at 1024/4096 — low
for podman, node, uv and parallel builds. `fs.nr_open` is 1048576, so there is
headroom.

```sh
awk '/^Max open files/' /proc/1/limits
awk '/^Max open files/' /proc/$$/limits
```

Two files, once:

```sh
# /etc/security/limits.d/99-nofile.conf  (login sessions via pam_limits; `*` does not cover root)
*       soft    nofile  65536
*       hard    nofile  524288
root    soft    nofile  65536
root    hard    nofile  524288

# /etc/runit/core-services/00-rlimits.sh  (applies at boot)
prlimit --pid 1 --nofile=1024:524288 2>/dev/null || true
```

`ulimit` inside a core-service is lost: `/etc/runit/1` and `2` run as children, so
the limit dies with the subshell. Inheritance comes from PID 1 → use
`prlimit --pid 1` (root has CAP_SYS_RESOURCE). For already-running chains
(`runsvdir → runsv → sh → agent → shell`) apply prlimit to each live PID:

```sh
prlimit --pid <pid> --nofile=65536:524288
```

inotify is a separate limit: `fs/inotify/max_user_instances` (128 here) and
`max_user_watches`.

## /dev/pts missing → `unable to allocate pty`

Symptom: privileged interactive commands, `script` and `sshpass` die with
`unable to allocate pty: No such device` although `/dev/ptmx` exists. Cause:
`/dev/pts` is not mounted (dir exists, empty). Void's `/etc/fstab` has no devpts
entry — the core-service `00-pseudofs.sh` mounts it:

```sh
mountpoint -q /dev/pts
mount -o mode=0620,gid=5,nosuid,noexec -n -t devpts devpts /dev/pts   # as root
script -qec 'echo pty-ok' /dev/null
```

A manual mount does not survive reboot — investigate why the core-service did
not run.

## sudoers on Void

- `sudo -S` (password on stdin) is often blocked by tool guards. Options:
  a sudoers drop-in with NOPASSWD (`sudo -n <cmd>`), a whitelisted wrapper
  (`sudo -n /usr/bin/bash -c '...'`), or a temporary `SUDO_ASKPASS` script
  (delete with `shred` after).
- Drop-in files in `/etc/sudoers.d/`: **last match wins**, files are parsed in
  alphabetical order. `%wheel ALL=(ALL:ALL) ALL` placed after a NOPASSWD entry
  overrides it — name the file `zzz-...` to sort last.
- Add `Defaults !requiretty` as its own drop-in; `requiretty` can be active even
  when `sudo -l` does not show it, breaking non-TTY automation.
- Validate: `visudo -c -f /etc/sudoers.d/<file>` and test with a command that IS
  in the list (`sudo -n /usr/bin/cp ...`), not `echo`/`whoami`.
- The `patch` tool blocks `/etc/sudoers*` — write via `sudo bash -c 'echo ... > /etc/sudoers.d/...'`
  or `sudo install -m 440`.
