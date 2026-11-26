#!/bin/sh
for a in "$@"; do case "$a" in /[Oo][Uu][Tt]:*|-[Oo][Uu][Tt]:*) touch "${a#*:}"; exit 0;; esac; done
shift; touch "$1"; exit 0
