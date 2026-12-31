# Image for the firewalld leg of ../test-linux-firewall.sh.
FROM fedora@sha256:f01112b9a1f1d0504ad962d9adfa401425033f8ab067e0a821904ebdde5b8ca5
RUN dnf -y install firewalld iproute nftables python3 dbus-daemon procps-ng && dnf clean all
