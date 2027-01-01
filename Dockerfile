# claude-mem's own files come unpatched from one upstream commit (`hub.sh commit`).
# The archive, not a git source: the repository is over 1 GB, one commit's files 36 MB.
FROM oven/bun:1.5-debian AS upstream
ARG UPSTREAM_COMMIT
ADD https://codeload.github.com/thedotmack/claude-mem/tar.gz/${UPSTREAM_COMMIT} /upstream.tar.gz
WORKDIR /upstream
RUN tar -xzf /upstream.tar.gz --strip-components=1
RUN bun -e 'console.log(JSON.stringify({version: require("./package.json").version, commit: process.env.UPSTREAM_COMMIT}))' > /version.json

FROM oven/bun:1.5-debian AS app
WORKDIR /hub
COPY --from=upstream /upstream/services/sync-api/package.json /upstream/services/sync-api/bun.lock ./
RUN bun install --frozen-lockfile --production
COPY --from=upstream /upstream/services/sync-api/src ./src
WORKDIR /front
COPY front/package.json front/bun.lock ./
RUN bun install --frozen-lockfile --production
COPY --from=upstream /upstream/src/shared/media-contract.ts ./src/shared/
COPY --from=upstream /upstream/src/services/media/converter.ts ./src/services/media/
COPY --from=upstream /version.json ./
COPY front/front.ts ./
RUN mkdir /data && chown bun:bun /data
USER bun
EXPOSE 8787
CMD ["bun", "run", "front.ts"]

# The real claude-mem client, for test/run.sh only.
FROM oven/bun:1.5-debian AS client-test
WORKDIR /client
COPY front/package.json front/bun.lock ./
RUN bun install --frozen-lockfile
COPY --from=upstream /upstream/src ./src
COPY test/clients.ts ./
ENTRYPOINT ["bun", "run", "clients.ts"]
