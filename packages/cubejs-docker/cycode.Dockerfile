# --- [cycode] Slim CubeJS image with ClickHouse driver only ---
# Based on upstream latest-debian-jdk.Dockerfile but without JDK/JDBC drivers.
# Rust native binary is recompiled to support hasAny/hasAll filter deserialization.

FROM node:22.20.0-bookworm-slim AS builder

WORKDIR /cube
COPY . .

RUN yarn policies set-version v1.22.22
RUN yarn config set network-timeout 120000 -g

RUN apt-get update \
    && apt-get install -y python3 python3.11 libpython3.11-dev gcc g++ make cmake ca-certificates curl \
    && rm -rf /var/lib/apt/lists/*

# Install Rust toolchain (needed to compile native binary with hasAny/hasAll)
RUN curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y
ENV PATH="/root/.cargo/bin:${PATH}"

# Full install (dev deps needed for TypeScript compilation + cargo-cp-artifact)
RUN yarn install --network-timeout 600000

# Build TypeScript sources
RUN yarn tsc

# Rebuild native binary from source with hasAny/hasAll filter operators
RUN cd packages/cubejs-backend-native && npm run native:build-release

# Reinstall prod-only to drop dev dependencies, then clean
RUN yarn install --prod --network-timeout 600000 \
    && rm -rf /cube/node_modules/duckdb/src \
    && rm -rf /cube/target \
    && rm -rf /root/.cargo \
    && yarn cache clean

FROM node:22.20.0-bookworm-slim

ARG IMAGE_VERSION=unknown

ENV CUBEJS_DOCKER_IMAGE_VERSION=$IMAGE_VERSION
ENV CUBEJS_DOCKER_IMAGE_TAG=cycode

RUN groupadd cube && useradd -ms /bin/bash -g cube cube \
    && DEBIAN_FRONTEND=noninteractive \
    && apt-get update \
    && apt-get install --only-upgrade -y linux-libc-dev libpng16-16 libssl3 openssl gpgv libglib2.0-0 libpam-modules libpam-modules-bin libpam-runtime libpam0g \
    && apt-get install -y --no-install-recommends libssl3 python3.11 libpython3.11-dev \
    && rm -rf /var/lib/apt/lists/* \
    && npm install -g npm@11.9.0 \
    && mkdir /cube \
    && chown -R cube:cube /tmp /cube /usr

USER cube
WORKDIR /cube

RUN yarn policies set-version v1.22.22

ENV NODE_ENV=production

COPY --chown=cube:cube --from=builder /cube .

ENV NODE_PATH=/cube/conf/node_modules:/cube/node_modules
ENV PYTHONUNBUFFERED=1
RUN ln -s /cube/node_modules/.bin/cubejs /usr/local/bin/cubejs
RUN ln -s /cube/node_modules/.bin/cubestore-dev /usr/local/bin/cubestore-dev

WORKDIR /cube/conf

EXPOSE 4000

CMD ["cubejs", "server"]
