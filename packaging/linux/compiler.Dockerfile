# The compiler for the Linux libraries that Godot Couch ships: its C++ runtime and glibc are old enough
# for Ubuntu 22.04, Debian 12 and everything newer.
FROM ubuntu@sha256:f8094bc50f643efc04935a4bc01e4050c7e117cfaefc6653c8215aa876f7762f
RUN apt-get update && apt-get install -y --no-install-recommends g++-12 && rm -rf /var/lib/apt/lists/*
