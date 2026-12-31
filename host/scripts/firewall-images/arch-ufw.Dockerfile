# Image for the ufw leg of ../test-linux-firewall.sh.
FROM archlinux@sha256:2ae190ae22928877ca9c8c3b6f4843db3462597fea2c376958402e05715f731c
RUN pacman -Syu --noconfirm --needed ufw iptables iproute2 python && pacman -Scc --noconfirm
