FROM alpine:3 AS builder

ARG MM_VERSION
ENV MM_VERSION=${MM_VERSION}
ARG SENTRY_ENABLED
ENV SENTRY_ENABLED=${SENTRY_ENABLED}

WORKDIR /app

ADD  "https://github.com/MegaMek/megamek/releases/download/v${MM_VERSION}/megamek-${MM_VERSION}.tar.gz" /tmp/megamek.tar.gz
RUN mkdir -p /app/megamek && tar --strip-components=1 -zxvf /tmp/megamek.tar.gz -C /app/megamek
RUN mv megamek/docs/mm-revision.txt /app/mm-revision.txt
RUN rm -rf megamek/data/fonts
RUN rm -rf megamek/data/forcegenerator
RUN rm -rf megamek/data/images
RUN rm -rf megamek/data/names
RUN rm -rf megamek/data/rat
RUN rm -rf megamek/data/scenarios
RUN rm -rf megamek/data/sounds
RUN rm -rf megamek/docs
RUN mkdir megamek/docs
RUN mv /app/mm-revision.txt megamek/docs/mm-revision.txt
RUN rm -rf megamek/*.exe
RUN rm -rf megamek/*.sh
RUN rm megamek/sentry.properties
RUN echo "enabled=${SENTRY_ENABLED}" > megamek/sentry.properties

FROM eclipse-temurin:21-noble

RUN export DEBIAN_FRONTEND=noninteractive DEBCONF_NONINTERACTIVE_SEEN=true \
  && apt-get -q update \
  && apt-get -q full-upgrade -y \
  && apt-get clean && \
  useradd --user-group --create-home --system --skel /dev/null --home-dir /app megamek

WORKDIR /app
# 2346 is the game port. 2347 is the optional status page (-statusport, MegaMek/megamek#9832): publish it on
# the host as 127.0.0.1:2347:2347 only, so just the local web server can reach it.
EXPOSE 2346 2347
USER megamek

COPY --from=builder --chown=megamek:megamek /app/megamek/ /app/

# The server writes /save and autosave files here. Making the folder now, as the megamek user, means a volume
# mounted on it starts out writable. Mount a volume here, or every save is lost when the container is removed.
RUN mkdir -p /app/savegames
VOLUME /app/savegames

# Java4Shell (CVE-2026-114938): the JIT's fast Base64 decoder can write past its buffer on AVX-512 CPUs,
# and unit icons from players are Base64. This uses the plain decoder instead, as the MegaMek launchers do.
ENTRYPOINT ["java", "-XX:-UseBASE64Intrinsics", "-jar", "MegaMek.jar"]
CMD ["-dedicated", "-port", "2346"]
