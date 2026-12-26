#!/usr/bin/env bash
# Runs the built backend and frontend images together against a real Postgres
# and logs in through the frontend, then checks both shut down cleanly.
#
# usage: smoke-test.sh <backend-image> <frontend-image>
#
# Run from the repository root. Starts its own Postgres and applies
# backend/migrations, so it needs only Docker, with ports 3000, 5432 and 8080
# free. The containers are removed on exit, after their logs are printed.
set -euo pipefail

backend="${1:?backend image}"
frontend="${2:?frontend image}"
database_url='postgres://starterapp:starterapp@localhost:5432/starterapp?sslmode=disable'
email=smoke@example.com
password=smoke-test-password-not-for-production
signing_key="$(head -c 32 /dev/urandom | base64)" # throwaway, new on every run

cleanup() {
  for c in starterapp-smoke-backend starterapp-smoke-frontend; do
    echo "--- $c logs"
    docker logs "$c" 2>&1 || true
  done
  docker rm -fv starterapp-smoke-backend starterapp-smoke-frontend starterapp-smoke-db >/dev/null 2>&1 || true
}
trap cleanup EXIT

fail() {
  echo "::error::$1"
  exit 1
}

# wait_for <url> <container>
wait_for() {
  for _ in $(seq 1 30); do
    if curl -fsS "$1" >/dev/null 2>&1; then return 0; fi
    [ "$(docker inspect -f '{{.State.Running}}' "$2")" = true ] || break
    sleep 2
  done
  fail "$2 never answered $1"
}

docker run -d --name starterapp-smoke-db --network host \
  -e POSTGRES_USER=starterapp -e POSTGRES_PASSWORD=starterapp -e POSTGRES_DB=starterapp \
  mirror.gcr.io/library/postgres:16-alpine >/dev/null
ready=
for _ in $(seq 1 30); do
  # -h forces TCP: the image's temporary init server listens on a socket only.
  if docker exec starterapp-smoke-db pg_isready -q -h 127.0.0.1 -U starterapp; then
    ready=1
    break
  fi
  sleep 2
done
[ -n "$ready" ] || fail "PostgreSQL never became ready"

docker run --rm --network host -v "$PWD/backend/migrations:/migrations:ro" \
  migrate/migrate:v4.20.1 -path=/migrations "-database=$database_url" up

docker run -d --name starterapp-smoke-backend --network host \
  -e "DATABASE_URL=$database_url" \
  -e "SESSION_SIGNING_SECRET=$signing_key" \
  "$backend" >/dev/null
wait_for http://localhost:8080/ready starterapp-smoke-backend

echo "$password" | docker exec -i starterapp-smoke-backend provision-operator -email "$email"

docker run -d --name starterapp-smoke-frontend --network host \
  -e BACKEND_URL=http://localhost:8080 \
  "$frontend" >/dev/null
wait_for http://localhost:3000/health starterapp-smoke-frontend

# login <password>: submits the login form and prints the response headers.
# The server takes itself to be behind TLS, as it is behind the compose proxy,
# so the form's Origin is https although this request is made over plain HTTP.
login() {
  curl -sS -o /dev/null -D - http://localhost:3000/login \
    -H 'Origin: https://localhost:3000' \
    -H 'Accept: text/html' \
    --data-urlencode "email=$email" --data-urlencode "password=$1"
}

if login wrong-password | grep -qi '^set-cookie: starterapp_session='; then
  fail "a wrong password was given a session"
fi

headers="$(login "$password")"
grep -qi '^location: /dashboard' <<<"$headers" || fail "login did not redirect to the dashboard: $headers"
cookie="$(grep -i '^set-cookie: starterapp_session=' <<<"$headers" | sed 's/^[^:]*: //; s/;.*//' | tr -d '\r')"
[ -n "$cookie" ] || fail "login set no session cookie"

page="$(curl -fsS -H "Cookie: $cookie" http://localhost:3000/dashboard)"
grep -qF "$email" <<<"$page" || fail "the dashboard did not show the signed-in operator"
echo "logged in through the frontend and loaded the dashboard"

for c in starterapp-smoke-frontend starterapp-smoke-backend; do
  docker stop --time 20 "$c" >/dev/null
  exit_code=$(docker inspect -f '{{.State.ExitCode}}' "$c")
  [ "$exit_code" = 0 ] || fail "$c exited with code $exit_code on SIGTERM"
done
