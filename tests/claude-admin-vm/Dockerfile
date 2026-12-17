FROM debian:trixie
# A stand-in for the Claude admin VM right after its first boot: Debian 13
# (the same release as its genericcloud image), with only what cloud-init
# leaves there: systemd, sshd, sudo, python3 (with python3-apt, as on the
# image), curl, and an admin login with
# passwordless sudo. Anything else the playbook needs, it has to install
# itself, which is what scripts/test-claude-admin-vm.sh checks.
# Package lists stay, as on the cloud image.
RUN apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
      systemd systemd-sysv dbus openssh-server sudo python3 python3-apt curl ca-certificates \
    && useradd -m -s /bin/bash admin && echo 'admin ALL=(ALL) NOPASSWD:ALL' > /etc/sudoers.d/90-cloud-init-users \
    && mkdir -p /home/admin/.ssh && systemctl enable ssh
# git trusts the test's repo copy whoever owns it (only in this test image).
RUN printf '[safe]\n\tdirectory = *\n' > /etc/gitconfig
COPY key.pub /home/admin/.ssh/authorized_keys
RUN chown -R admin:admin /home/admin/.ssh && chmod 600 /home/admin/.ssh/authorized_keys
CMD ["/sbin/init"]
