#!/usr/bin/env bash
# Prepare a fresh Ubuntu 24.04 host as a box. Run it as root on the host, with the public key that may submit:
#   ssh root@HOST bash -s -- "$(cut -d' ' -f1,2 ~/.ssh/id_ed25519.pub)" < box/setup.sh
# Safe to run again. It installs Docker and Git, adds the user "kit", allows only key logins and only SSH in.
set -euo pipefail
die() { echo "setup: $*" >&2; exit 2; }
# One function, so Bash has read the whole script before any command can read from the same input.
main() {
  # SSH joins its arguments with spaces, so the key arrives as several words. Only its type and data are
  # kept: a comment is free text, and the shell on this host has already read it once.
  local key nl port ports settings user
  nl=$'\n' # bash 3.2 does not match a newline written inside the pattern
  key=$(awk 'NR == 1 { print $1, $2 }' <<< "$*")
  [[ $# -gt 0 && $* != *"$nl"* && $key =~ ^(ssh|ecdsa|sk)-[a-z0-9@.-]+\ [A-Za-z0-9+/=]+$ ]] ||
    die 'give the public SSH key that may submit jobs'
  ssh-keygen -lf - <<< "$key" > /dev/null 2>&1 || die 'that is not a valid public SSH key'
  [[ $(id -u) == 0 ]] || die 'run as root'

  export DEBIAN_FRONTEND=noninteractive
  apt-get update -q
  local packages=(ca-certificates git ufw unattended-upgrades)
  # A host image that ships Docker's own packages conflicts with Ubuntu's.
  command -v docker > /dev/null || packages+=(docker.io)
  apt-get install -y -q --no-install-recommends "${packages[@]}"
  docker info > /dev/null || die 'Docker is installed but its service is not running'

  # Docker group membership is root on this host. Use the box for nothing else.
  id kit > /dev/null 2>&1 || useradd --create-home --shell /bin/bash -p '*' kit # no password, but not locked: sshd without PAM refuses a locked user
  usermod -aG docker kit
  install -d -m 700 -o kit -g kit /home/kit/.ssh
  touch /home/kit/.ssh/authorized_keys
  # A last line with no newline would swallow the new key.
  [[ -z $(tail -c 1 /home/kit/.ssh/authorized_keys) ]] || echo >> /home/kit/.ssh/authorized_keys
  grep -qxF "$key" /home/kit/.ssh/authorized_keys || echo "$key" >> /home/kit/.ssh/authorized_keys
  chown kit:kit /home/kit/.ssh/authorized_keys
  chmod 600 /home/kit/.ssh/authorized_keys

  # sshd keeps the first value it reads, so this file must sort before any the host image ships.
  printf 'PasswordAuthentication no\nKbdInteractiveAuthentication no\nPubkeyAuthentication yes\n' > /etc/ssh/sshd_config.d/00-workflow-kit.conf
  sshd -t
  # Asked for each user, because plain `sshd -T` does not apply Match blocks.
  for user in root kit ${SUDO_USER:+"$SUDO_USER"}; do
    settings=$(sshd -T -C "user=$user,host=localhost,addr=203.0.113.1")
    [[ $(grep -cxE '(password|kbdinteractive)authentication no|pubkeyauthentication yes' <<< "$settings") == 3 ]] ||
      die "password logins are still on, or key logins off, for $user: another sshd setting overrides /etc/ssh/sshd_config.d/00-workflow-kit.conf"
  done
  # With socket activation the service may not be running yet; it reads the file when it starts.
  ! systemctl is-active --quiet ssh || systemctl reload ssh
  # Every port SSH is reached on stays open: sshd's own, systemd's socket (where Ubuntu 24.04 moves the
  # port) and the one this session came in on. Ports that a container publishes bypass ufw.
  ports=$({
    awk '$1 == "port" { print $2 }' <<< "$settings"
    sed -n 's/^listenaddress .*[].0-9]:\([0-9][0-9]*\)$/\1/p' <<< "$settings"
    # One socket can listen on several addresses, all on one line.
    systemctl show -p Listen --value ssh.socket 2> /dev/null | grep -oE ':[0-9]+ \(Stream\)' | tr -dc '0-9\n' || :
    echo "${SSH_CONNECTION:+${SSH_CONNECTION##* }}"
  } | { grep -E '^[0-9]+$' || :; } | sort -u)
  [[ -n $ports ]] || die 'could not tell which port SSH uses, so the firewall was left alone'
  # Allowed first, so a failure part way cannot leave SSH shut out.
  while read -r port; do ufw allow "$port/tcp" < /dev/null; done <<< "$ports"
  ufw default deny incoming
  # Some hosts answer DNS themselves; without this their containers cannot resolve names.
  ufw allow in on docker0 to any port 53
  ufw --force enable

  # Weekly: stopped containers, build cache and untagged images older than a week go. Images with a name stay,
  # because Docker cannot tell when one was last used and a locally built image cannot be pulled again.
  # A systemd timer, because a minimal image has no cron.
  printf '[Service]\nType=oneshot\nExecStart=%s system prune -f --filter until=168h\n' "$(command -v docker)" \
    > /etc/systemd/system/workflow-kit-prune.service
  printf '[Timer]\nOnCalendar=weekly\nPersistent=true\n[Install]\nWantedBy=timers.target\n' \
    > /etc/systemd/system/workflow-kit-prune.timer
  systemctl daemon-reload
  systemctl enable --now --quiet workflow-kit-prune.timer
  echo 'Box ready. Put its address in ~/.ssh/config with "User kit", then name that host in box.json.'
}
main "$@" < /dev/null
