# check=skip=InvalidDefaultArgInFrom
ARG DEBIAN_SUITE
FROM debian:${DEBIAN_SUITE}

ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        kmod \
        nfs-kernel-server \
        tftpd-hpa \
        iproute2 \
        procps \
    && rm -rf /var/lib/apt/lists/* \
    && mkdir -p /srv/tftp /export/rootfs /run/rpcbind

COPY entrypoint.sh /usr/local/sbin/netboot-entrypoint.sh
RUN chmod 0755 /usr/local/sbin/netboot-entrypoint.sh

EXPOSE 69/udp 2049/tcp 2049/udp 20048/tcp 20048/udp

ENTRYPOINT ["/usr/local/sbin/netboot-entrypoint.sh"]
