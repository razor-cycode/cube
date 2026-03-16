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

# Fix transitive dependency vulnerabilities via yarn resolutions
RUN node -e " \
  const pkg = require('./package.json'); \
  pkg.resolutions = Object.assign(pkg.resolutions || {}, { \
    'lodash': '4.17.21', \
    'axios': '>=1.13.5', \
    'qs': '>=6.14.1', \
    'form-data': '>=4.0.4', \
    'tar': '>=7.5.11', \
    'fast-xml-parser': '>=5.3.4', \
    'glob': '>=10.5.0', \
    'ws': '>=7.5.10', \
    'basic-ftp': '>=5.2.0', \
    'minimatch': '>=10.2.3', \
    'flatted': '>=3.4.0', \
    'undici': '>=6.24.0' \
  }); \
  require('fs').writeFileSync('./package.json', JSON.stringify(pkg, null, 2)); \
"

# Full install (dev deps needed for TypeScript compilation + cargo-cp-artifact)
RUN yarn install --network-timeout 600000

# Build TypeScript sources
RUN yarn tsc

# Fix Rust dependency vulnerabilities before building native binary
RUN cd rust/cubesql && cargo update quinn-proto \
    && cd /cube/rust/cubestore \
    && cargo update quinn-proto \
    && cargo update crossbeam-channel@0.3.9 \
    && cargo update crossbeam-utils@0.6.6 \
    && cargo update crossbeam-utils@0.7.2 \
    && cargo update lru@0.6.6

# Rebuild native binary from source with hasAny/hasAll filter operators
RUN cd packages/cubejs-backend-native && npm run native:build-release

# Preserve cubestore binary before prod reinstall (it may get removed as a workspace dep)
RUN cp -r /cube/node_modules/@cubejs-backend/cubestore /tmp/cubestore-backup 2>/dev/null || true

# Reinstall prod-only to drop dev dependencies, then clean
RUN yarn install --prod --network-timeout 600000 \
    && if [ ! -d /cube/node_modules/@cubejs-backend/cubestore ]; then \
         cp -r /tmp/cubestore-backup /cube/node_modules/@cubejs-backend/cubestore; \
       fi \
    && rm -rf /tmp/cubestore-backup \
    && rm -rf /cube/node_modules/duckdb/src \
    && rm -rf /cube/target \
    && rm -rf /root/.cargo \
    && rm -rf /cube/rust \
    && find /cube -name "*.jar" -delete \
    && yarn cache clean

FROM node:22.20.0-bookworm-slim

ARG IMAGE_VERSION=unknown

ENV CUBEJS_DOCKER_IMAGE_VERSION=$IMAGE_VERSION
ENV CUBEJS_DOCKER_IMAGE_TAG=cycode

RUN groupadd cube && useradd -ms /bin/bash -g cube cube \
    && DEBIAN_FRONTEND=noninteractive \
    && apt-get update \
    && apt-get upgrade -y \
    && apt-get install -y --no-install-recommends libssl3 python3.11 libpython3.11-dev \
    && rm -rf /var/lib/apt/lists/* \
    && npm install -g npm@latest \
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
