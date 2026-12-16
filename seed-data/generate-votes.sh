#!/bin/sh

URL="${VOTE_URL:-http://nginx:8000/}"

ab -n 1000 -c 50 -p posta -T "application/x-www-form-urlencoded" "$URL"
ab -n 1000 -c 50 -p postb -T "application/x-www-form-urlencoded" "$URL"
ab -n 1000 -c 50 -p posta -T "application/x-www-form-urlencoded" "$URL"
