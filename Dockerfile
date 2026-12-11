FROM debian:bookworm-slim

# fortune + cowsay give the app its output, netcat-openbsd provides `nc -lN` used by wisecow.sh
RUN apt-get update \
    && apt-get install -y --no-install-recommends fortune-mod fortunes-min cowsay netcat-openbsd \
    && rm -rf /var/lib/apt/lists/*

# Debian installs fortune and cowsay under /usr/games
ENV PATH="/usr/games:${PATH}" \
    LANG=C.UTF-8

# Run as an unprivileged user. wisecow.sh creates a named pipe in its working
# directory, so the working directory has to be writable by this user.
RUN useradd --create-home --uid 10001 --shell /usr/sbin/nologin wisecow
COPY --chmod=0755 wisecow.sh /opt/wisecow/wisecow.sh
# No --chmod here: BuildKit would give that mode to the web/ folder it creates too, and a
# folder without the execute bit can't be opened by the non-root user.
COPY web/index.html /opt/wisecow/web/index.html

# CI passes the commit SHA so the page can show which commit the running image came from
ARG APP_VERSION=dev
ENV APP_VERSION=${APP_VERSION}

USER 10001
WORKDIR /home/wisecow

EXPOSE 4499
CMD ["/opt/wisecow/wisecow.sh"]
