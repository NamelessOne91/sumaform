#!/bin/bash
# Run by the GCE guest environment at every boot, as root. Writes its exit code to the status file, which the
# provisioning waits for: setup runs once, later boots exit as soon as they see it succeeded.
STATUS=/var/lib/sumaform-startup
[ "$(cat $STATUS 2>/dev/null)" = 0 ] && exit 0
trap 'echo $? > $STATUS' EXIT
set -ex

%{ if !public_instance ~}
echo root:linux | chpasswd
mkdir -p -m 700 /root/.ssh
# overwrite: cloud-init (Ubuntu) may have put "please login as" restricted entries there
cat > /root/.ssh/authorized_keys <<'EOF'
%{ for key in authorized_keys ~}
${key}
%{ endfor ~}
EOF
chmod 600 /root/.ssh/authorized_keys
# sshd keeps the first value it reads: put ours before the image defaults
if grep -qs '^Include /etc/ssh/sshd_config.d/' /etc/ssh/sshd_config /usr/etc/ssh/sshd_config; then
  printf 'PermitRootLogin yes\nPasswordAuthentication yes\n' > /etc/ssh/sshd_config.d/00-sumaform.conf
else
  sed -i '1i PermitRootLogin yes\nPasswordAuthentication yes' /etc/ssh/sshd_config
fi
systemctl restart sshd || systemctl restart ssh
%{ endif ~}

%{ if startswith(image, "ubuntu") ~}
mkdir -p /etc/apt/keyrings
curl -fsSL "${tools_repo}Release.key" | gpg --dearmor > /etc/apt/keyrings/uyuni-tools.gpg
echo "deb [signed-by=/etc/apt/keyrings/uyuni-tools.gpg] ${tools_repo} /" > /etc/apt/sources.list.d/tools_pool_repo.list
apt-get -o DPkg::Lock::Timeout=600 update
DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=600 install -y venv-salt-minion
%{ endif ~}
%{ if startswith(image, "rhel") ~}
cat > /etc/yum.repos.d/tools_pool_repo.repo <<'EOF'
[tools_pool_repo]
name=tools_pool_repo
baseurl=${tools_repo}
enabled=1
gpgcheck=0
priority=98
EOF
dnf install -y venv-salt-minion
%{ endif ~}
%{ if startswith(image, "sles") || startswith(image, "opensuse") ~}
zypper --non-interactive addrepo -G ${tools_repo} tools_pool_repo
zypper --non-interactive refresh tools_pool_repo
zypper --non-interactive install venv-salt-minion
%{ endif ~}
%{ if startswith(image, "opensuse") ~}
# WORKAROUND: instance might already have some repos that end up conflicting with the ones we want to install.
# Possible bug in zypper's Salt module
zypper removerepo --all
zypper --non-interactive modifyservice --disable openSUSE || true
zypper --non-interactive removeservice openSUSE || true
%{ endif ~}
