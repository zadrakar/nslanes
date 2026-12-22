#!/bin/sh
# A "device on the desk" for test-link.sh: qemu's guestfwd runs this for every connection to it
cr=$(printf '\r')
while IFS= read -r line && [ "${line%"$cr"}" != "" ]; do :; done
printf 'HTTP/1.0 200 OK\r\nContent-Type: text/plain\r\nConnection: close\r\n\r\nbench device\n'
