# Ansible のロールを試すための使い捨て環境。systemd を PID 1 で動かす。
FROM ubuntu:24.04
RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      systemd systemd-sysv dbus nginx openssh-server curl ca-certificates python3 python3-pip ufw \
 && pip install --no-cache-dir --break-system-packages ansible-core==2.21.6 \
 && rm -rf /var/lib/apt/lists/*
CMD ["/sbin/init"]
