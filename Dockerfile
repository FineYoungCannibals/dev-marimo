# syntax=docker/dockerfile:1
#
# Derived marimohub hub image for this deployment.
#
# The published hub image (ghcr.io/marimo-team/marimohub) does NOT ship the
# `docker` CLI that the `docker` compute backend shells out to (it talks to the
# host daemon through the mounted /var/run/docker.sock — no daemon in the image).
# This thin layer adds the static CLI, per marimohub docs/deploying/single-instance.md.
#
# Base is pinned to the hub version so rebuilds don't silently upgrade the hub —
# bump deliberately (update both this tag and the image tag in docker-compose.yml).
# Note: static CLI URL below is x86_64; switch to the aarch64 URL if the host arch changes.

FROM ghcr.io/marimo-team/marimohub:0.7.4

ADD https://download.docker.com/linux/static/stable/x86_64/docker-28.3.2.tgz /tmp/docker.tgz
RUN tar -xzf /tmp/docker.tgz -C /tmp \
	&& mv /tmp/docker/docker /usr/local/bin/docker \
	&& rm -rf /tmp/docker*