# Camdwell camera server as a container image.
# Build from the repository root after `zsh tools/package-linux.sh` (it leaves dist/camdwell_linux_amd64):
#   docker build -f packaging/docker/Dockerfile -t camdwell .
# Run with the host's network, so that Camdwell can find cameras (discovery uses multicast, which a container's own
# network does not pass): see packaging/docker/compose.yaml.
FROM debian:trixie-slim
# FFmpeg lets Camdwell notice movement and take pictures for events; libcurl and certificates let it fetch its
# recognition files.
RUN apt-get update && apt-get install -y --no-install-recommends ffmpeg ca-certificates tzdata libcurl4t64 libargon2-1 \
 && rm -rf /var/lib/apt/lists/* \
 && useradd --system --uid 8719 --home /var/lib/camdwell --shell /usr/sbin/nologin camdwell \
 && install -d -o camdwell -g camdwell -m 700 /var/lib/camdwell
COPY --chmod=755 dist/camdwell_linux_amd64 /usr/local/bin/camdwell
USER camdwell
VOLUME /var/lib/camdwell
EXPOSE 8719
LABEL org.opencontainers.image.source="https://github.com/camdwell/camdwell" \
      org.opencontainers.image.description="Camdwell camera server: finds your cameras, shows them on one screen and records them" \
      org.opencontainers.image.licenses="AGPL-3.0-only"
# healthy while the server answers on its port (8719 unless --port is given)
HEALTHCHECK --interval=60s --timeout=5s CMD ["bash", "-c", "exec 3<>/dev/tcp/127.0.0.1/8719"]
ENTRYPOINT ["/usr/local/bin/camdwell", "--data", "/var/lib/camdwell"]
