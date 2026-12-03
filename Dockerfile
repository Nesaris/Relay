# syntax=docker/dockerfile:1
# Relay 2 : trois images, construites d'ici.
#   relay        : Node seul, aucune dépendance d'exécution (node:sqlite et
#                  Argon2id sont dans le moteur) ;
#   relay-caddy  : Caddy avec le module DNS Cloudflare, compilé ici depuis
#                  ses sources (sommes Go vérifiées), posé seul sur une image
#                  vide, sans shell ni utilisateur root ;
#   relay-dns    : dnsmasq, pour que les noms servis par Relay mènent ici.
# Image de base épinglée par empreinte (index multi-architecture amd64 +
# arm64) : une étiquette peut être déplacée, une empreinte non.
ARG NODE_IMAGE=node:24.22.3-alpine@sha256:116b800c3754b440ee0aa3ed2f20f5bf3d99a554bfd9adeea09ea8017f6e85f5
# La chaîne Go qui compile Caddy, épinglée elle aussi.
ARG GO_IMAGE=golang:1.27.4-alpine@sha256:70bd7ddea8b6cbe5d6943cde279d6b67feb10cc924fb9100d1d8757c1575b280

# Caddy et son module DNS Cloudflare (certificats Let's Encrypt par le défi
# DNS, pour les noms locaux d'un domaine chez Cloudflare), compilés depuis les
# sources avec la dernière chaîne Go. Chaque module téléchargé est contrôlé par
# go.sum et la base de sommes publique (sum.golang.org) : un code modifié en
# route ne compile pas. Les dépendances dont la version corrigée n'est pas
# encore celle de Caddy montent ici, à une version fixée (à retirer quand Caddy
# les reprend). Binaire statique, posé seul sur une image vide.
FROM ${GO_IMAGE} AS caddy-binaire
ARG CADDY_VERSION=v2.11.9
ARG CF_DNS_VERSION=v0.2.4
ENV CGO_ENABLED=0 GOTOOLCHAIN=local GOFLAGS=-mod=mod GOSUMDB=sum.golang.org
WORKDIR /src
COPY caddy/main.go ./
RUN set -eu; \
    go mod init relay/caddy; \
    go get github.com/caddyserver/caddy/v2@${CADDY_VERSION} github.com/caddy-dns/cloudflare@${CF_DNS_VERSION}; \
    go get golang.org/x/net@v0.62.0 github.com/klauspost/compress@v1.20.2 \
      go.opentelemetry.io/otel@v1.47.0 go.opentelemetry.io/otel/sdk@v1.47.0 go.opentelemetry.io/otel/trace@v1.47.0 \
      go.opentelemetry.io/otel/sdk/log@v1.47.0; \
    go mod tidy; \
    go build -trimpath -ldflags "-s -w" -o /usr/local/bin/caddy .; \
    /usr/local/bin/caddy list-modules | grep -qx 'dns.providers.cloudflare'; \
    go version -m /usr/local/bin/caddy | grep -E "caddy/v2 |caddy-dns/cloudflare|x/net|klauspost/compress|otel/sdk |^/usr"; \
    mkdir -p /racine/data /racine/config /racine/run/caddy /racine/tmp; \
    chown -R 10002:10002 /racine/data /racine/config /racine/run/caddy; chmod 755 /racine/run/caddy; chmod 1777 /racine/tmp

FROM scratch AS caddy
COPY --from=caddy-binaire /usr/local/bin/caddy /caddy
COPY --from=caddy-binaire /etc/ssl/certs/ca-certificates.crt /etc/ssl/certs/ca-certificates.crt
COPY --from=caddy-binaire /racine/ /
# Ni root ni capacité : les ports 80 et 443 s'ouvrent par le sysctl
# net.ipv4.ip_unprivileged_port_start du conteneur (compose).
USER 10002:10002
ENV XDG_DATA_HOME=/data XDG_CONFIG_HOME=/config CADDY_ADMIN=unix//run/caddy/admin.sock|0666
EXPOSE 80 443 443/udp
ENTRYPOINT ["/caddy"]
CMD ["run", "--resume"]

# relay-dns : un résolveur pour la zone locale (tous ses noms vers cette
# machine), le reste transmis. dnsmasq seul, sans root : le port 53 s'ouvre par
# le sysctl net.ipv4.ip_unprivileged_port_start du conteneur (compose).
FROM ${NODE_IMAGE} AS dns
# Paquets du système à jour, et pas de npm, npx, corepack ni yarn : le service
# n'a aucune dépendance npm, ils n'ont rien à faire dans l'image.
RUN apk upgrade --no-cache && rm -rf /usr/local/lib/node_modules/npm /usr/local/lib/node_modules/corepack /usr/local/bin/npm /usr/local/bin/npx /usr/local/bin/corepack /opt/yarn-* /usr/local/bin/yarn /usr/local/bin/yarnpkg
# /etc/relay-hosts : les noms que Relay y écrit (volume partagé, lu seul ici).
RUN apk add --no-cache dnsmasq && addgroup -S -g 10003 dns && adduser -S -G dns -u 10003 -H -s /sbin/nologin dns \
 && mkdir -p /etc/relay-hosts && chown 10001:10001 /etc/relay-hosts && chmod 755 /etc/relay-hosts
USER 10003:10003
EXPOSE 53/udp 53/tcp
ENTRYPOINT ["dnsmasq", "--keep-in-foreground", "--log-facility=-", "--pid-file=", "--no-hosts", "--no-resolv", "--domain-needed", "--bogus-priv", "--cache-size=1000", "--hostsdir=/etc/relay-hosts", "--server=1.1.1.1", "--server=9.9.9.9"]

FROM ${NODE_IMAGE} AS relay
# Paquets du système à jour, et pas de npm, npx, corepack ni yarn : le service
# n'a aucune dépendance npm, ils n'ont rien à faire dans l'image.
RUN apk upgrade --no-cache && rm -rf /usr/local/lib/node_modules/npm /usr/local/lib/node_modules/corepack /usr/local/bin/npm /usr/local/bin/npx /usr/local/bin/corepack /opt/yarn-* /usr/local/bin/yarn /usr/local/bin/yarnpkg
RUN apk add --no-cache tini \
 && addgroup -S -g 10001 relay && adduser -S -G relay -u 10001 -H -s /sbin/nologin relay \
 && mkdir -p /data /run/caddy /run/dns && chown relay:relay /data /run/dns && chmod 700 /data && chmod 755 /run/dns && chown 10002:10002 /run/caddy && chmod 755 /run/caddy
WORKDIR /app
COPY package.json nouveautes.json ./
COPY socle ./socle
COPY src ./src
COPY web ./web
USER relay
ENV NODE_ENV=production DATA_DIR=/data PORT=8095
EXPOSE 8095
VOLUME ["/data"]
HEALTHCHECK --interval=30s --timeout=5s --start-period=20s --retries=3 \
  CMD ["node", "-e", "fetch('http://127.0.0.1:8095/api/health').then(r => process.exit(r.ok ? 0 : 1), () => process.exit(1))"]
ENTRYPOINT ["/sbin/tini", "--"]
CMD ["node", "--disable-warning=ExperimentalWarning", "src/main.js"]
