#!/usr/bin/env bash
# End-to-end test of the origin lockdown (spec §5) on this machine -- no Cloudflare, no
# production. Builds the nginx image and runs it twice against dummy certificates and a
# stub upstream:
#
#   run A  "not Cloudflare": the image's real generated snippets. Connections from this host
#          arrive from the test network's gateway (10.99.0.1), which is not a Cloudflare
#          range, so every direct probe must be refused -- and the loopback healthcheck must
#          still pass.
#   run B  "Cloudflare":     snippets generated from fixtures/cloudflare-ips-plus-docker.json,
#          which adds 10.99.0.0/24, so this host counts as Cloudflare. Requests must reach
#          the upstream, real_ip must apply, host validation must still hold, and AOP must
#          behave the way snippets/ssl-params.conf currently says (optional -> no-cert 200,
#          on -> no-cert 400).
#   run C  "sign-in proxy": the run B snippets, with the /__/auth upstream name pointed at
#          stubs in the test network (docker --add-host). nginx must refuse an upstream whose
#          certificate it cannot verify, must accept one that chains to a CA in its trust
#          bundle, must send SNI and the upstream's own Host, and must not forward the
#          visitor's Cookie or Authorization header. A last request goes to the real upstream
#          to prove the image's CA bundle path and verify depth work against the live chain.
#
# Needs docker, curl, openssl, jq, and outbound HTTPS from docker (for C8). Usage (from anywhere): deployment/nginx/test/local-lockdown-test.sh
set -uo pipefail

root="$(cd "$(dirname "$0")/../../.." && pwd)"
nginx_dir="$root/deployment/nginx"
image="the-greatest-nginx:lockdown-test"
net="tg-lockdown-test"
upstream="tg-lockdown-upstream"
ctr="tg-lockdown-nginx"
auth_self="tg-lockdown-auth-self-signed"
auth_ca="tg-lockdown-auth-test-ca"
auth_host="the-greatest-books.firebaseapp.com"
auth_snippet="$nginx_dir/snippets/firebase-auth-proxy.conf"
http_port=18080
https_port=18443
work="$(mktemp -d)"

cleanup() {
  docker rm -f "$ctr" "$upstream" "$auth_self" "$auth_ca" >/dev/null 2>&1 || true
  docker network rm "$net" >/dev/null 2>&1 || true
  rm -rf "$work"
}
trap cleanup EXIT

failures=0
pass() { echo "PASS  $1"; }
fail() { echo "FAIL  $1 -- $2"; failures=$((failures + 1)); }

# --- fixtures -------------------------------------------------------------------------
# One dummy server cert per server_name in the template, or nginx refuses to start.
for h in $(grep -oE 'CERT_PATH\}/[A-Za-z0-9.-]+/fullchain' "$nginx_dir/the-greatest.conf.template" | cut -d/ -f2 | sort -u); do
  mkdir -p "$work/live/$h"
  openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj "/CN=$h" \
    -keyout "$work/live/$h/privkey.pem" -out "$work/live/$h/fullchain.pem" 2>/dev/null
done

# A throwaway CA standing in for Cloudflare's origin-pull CA, and a client cert it signed.
openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj "/CN=test-origin-pull-ca" \
  -keyout "$work/ca.key" -out "$work/ca.pem" 2>/dev/null
openssl req -newkey rsa:2048 -nodes -subj "/CN=test-client" \
  -keyout "$work/client.key" -out "$work/client.csr" 2>/dev/null
openssl x509 -req -in "$work/client.csr" -CA "$work/ca.pem" -CAkey "$work/ca.key" \
  -CAcreateserial -days 1 -out "$work/client.pem" 2>/dev/null

# The sign-in upstream stand-ins: one certificate nobody signed, and one signed by a throwaway
# CA that run C adds to a copy of the image's trust bundle. Both name the real upstream host,
# so the only difference nginx can see is who signed them.
openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj "/CN=$auth_host" \
  -addext "subjectAltName=DNS:$auth_host" \
  -keyout "$work/auth-self.key" -out "$work/auth-self.pem" 2>/dev/null
openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj "/CN=test-upstream-ca" \
  -keyout "$work/upstream-ca.key" -out "$work/upstream-ca.pem" 2>/dev/null
openssl req -newkey rsa:2048 -nodes -subj "/CN=$auth_host" \
  -keyout "$work/auth-ca.key" -out "$work/auth-ca.csr" 2>/dev/null
printf 'subjectAltName=DNS:%s\n' "$auth_host" > "$work/auth-ca.ext"
openssl x509 -req -in "$work/auth-ca.csr" -CA "$work/upstream-ca.pem" -CAkey "$work/upstream-ca.key" \
  -CAcreateserial -days 1 -extfile "$work/auth-ca.ext" -out "$work/auth-ca.pem" 2>/dev/null

mkdir -p "$work/snips"
"$nginx_dir/bin/generate-cloudflare-snippets.sh" "$work/snips" \
  "$nginx_dir/test/fixtures/cloudflare-ips-plus-docker.json" >/dev/null || { echo "generator failed"; exit 1; }

# --- image, network, stub upstream ------------------------------------------------------
docker build -q -t "$image" "$nginx_dir" >/dev/null || { echo "image build failed"; exit 1; }
docker network create --subnet 10.99.0.0/24 "$net" >/dev/null
# The stub upstream echoes the headers nginx forwards, so B9/B10 can check them.
cat > "$work/upstream.conf" <<'EOF'
server {
    listen 80 default_server;
    default_type text/plain;
    return 200 "host=$http_host xfh=$http_x_forwarded_host xff=$http_x_forwarded_for fwd=$http_forwarded cip=$http_client_ip\n";
}
EOF
docker run -d --name "$upstream" --network "$net" --network-alias web \
  -v "$work/upstream.conf:/etc/nginx/conf.d/default.conf:ro" nginx:alpine >/dev/null
# The sign-in upstream stubs echo what reaches them over TLS, the SNI name included. Fixed
# addresses so run C can point the upstream name at either one with --add-host.
cat > "$work/auth-upstream.conf" <<'EOF'
server {
    listen 443 ssl default_server;
    ssl_certificate /stub/cert.pem;
    ssl_certificate_key /stub/key.pem;
    default_type text/plain;
    return 200 "host=$http_host sni=$ssl_server_name cookie=$http_cookie authorization=$http_authorization\n";
}
EOF
docker run -d --name "$auth_self" --network "$net" --ip 10.99.0.50 \
  -v "$work/auth-upstream.conf:/etc/nginx/conf.d/default.conf:ro" \
  -v "$work/auth-self.pem:/stub/cert.pem:ro" -v "$work/auth-self.key:/stub/key.pem:ro" \
  nginx:alpine >/dev/null
docker run -d --name "$auth_ca" --network "$net" --ip 10.99.0.51 \
  -v "$work/auth-upstream.conf:/etc/nginx/conf.d/default.conf:ro" \
  -v "$work/auth-ca.pem:/stub/cert.pem:ro" -v "$work/auth-ca.key:/stub/key.pem:ro" \
  nginx:alpine >/dev/null

run_nginx() {   # run_nginx [extra docker run args...]
  docker rm -f "$ctr" >/dev/null 2>&1 || true
  docker run -d --name "$ctr" --network "$net" \
    -p "127.0.0.1:$http_port:80" -p "127.0.0.1:$https_port:443" \
    -e NGINX_ENVSUBST_OUTPUT_DIR=/etc/nginx/sites-enabled \
    -e WEB_HOST=web -e WEB_PORT=80 \
    -e CERT_PATH=/etc/letsencrypt/live -e KEY_PATH=/etc/letsencrypt/live \
    -v "$nginx_dir/nginx.conf:/etc/nginx/nginx.conf:ro" \
    -v "$nginx_dir/the-greatest.conf.template:/etc/nginx/templates/the-greatest.conf.template:ro" \
    -v "$nginx_dir/snippets/ssl-params.conf:/etc/nginx/snippets/ssl-params.conf:ro" \
    -v "$nginx_dir/snippets/proxy-params.conf:/etc/nginx/snippets/proxy-params.conf:ro" \
    -v "$auth_snippet:/etc/nginx/snippets/firebase-auth-proxy.conf:ro" \
    -v "$nginx_dir/snippets/cloudflare-only.conf:/etc/nginx/snippets/cloudflare-only.conf:ro" \
    -v "$work/live:/etc/letsencrypt/live:ro" \
    -v "$work/ca.pem:/etc/nginx/certs/cloudflare-origin-pull-ca.pem:ro" \
    "$@" "$image" >/dev/null
  # Wait until nginx itself -- not docker-proxy on the published ports, which accepts the
  # TCP connection immediately regardless of whether nginx is ready -- answers on both
  # ports. So a host-side probe can hit docker-proxy while nginx is still starting and get
  # the connection reset mid-handshake. Probing from inside the container makes
  # "connection refused" (curl exit 7) unambiguous: once nginx is listening, port 80
  # answers 444 (exit 52) and port 443 rejects the SNI-less handshake (exit 35).
  for _ in $(seq 1 120); do
    docker inspect -f '{{.State.Running}}' "$ctr" 2>/dev/null | grep -q true || break
    docker exec "$ctr" curl -s -o /dev/null --max-time 2 http://127.0.0.1:80/ >/dev/null 2>&1; a=$?
    docker exec "$ctr" curl -sk -o /dev/null --max-time 2 https://127.0.0.1:443/ >/dev/null 2>&1; b=$?
    [ "$a" -ne 7 ] && [ "$b" -ne 7 ] && return 0
    sleep 0.25
  done
  echo "nginx did not come up:"; docker logs "$ctr" 2>&1 | tail -20; exit 1
}

# expect_exit <name> "<accepted>" <curl args...>
#   <accepted> lists curl exit codes, and optionally http:<status> tokens accepted on exit 0.
expect_exit() {
  local name="$1" accepted="$2"; shift 2
  local code rc
  code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 "$@"); rc=$?
  if [[ " $accepted " == *" $rc "* ]] || { [ "$rc" -eq 0 ] && [[ " $accepted " == *" http:$code "* ]]; }; then
    pass "$name (curl exit $rc, http $code)"
  else
    fail "$name" "curl exit $rc, http $code; expected one of [$accepted]"
  fi
}

# expect_http <name> <status> <curl args...>
expect_http() {
  local name="$1" want="$2"; shift 2
  local code rc
  code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 "$@"); rc=$?
  if [ "$rc" -eq 0 ] && [ "$code" = "$want" ]; then pass "$name (http $code)"
  else fail "$name" "curl exit $rc, http $code; expected http $want"; fi
}

music="thegreatestmusic.org"

echo "== run A: this host is NOT Cloudflare (image's real snippets)"
run_nginx
# 52/56 over HTTP/1.1, 92 over HTTP/2: nginx closed the connection (444); http 400 once ssl_verify_client is on
expect_exit "A1 HTTPS with correct SNI is refused"        "52 56 92 http:400" -k --resolve "$music:$https_port:127.0.0.1" "https://$music:$https_port/"
expect_exit "A2 HTTPS with no SNI is rejected at handshake" "35"   -k "https://127.0.0.1:$https_port/"
expect_exit "A3 HTTPS with unknown SNI is rejected at handshake" "35" -k --resolve "evil.test:$https_port:127.0.0.1" "https://evil.test:$https_port/"
expect_exit "A4 HTTP with forged X-Forwarded-Proto is refused" "52 56" -H "Host: $music" -H "X-Forwarded-Proto: https" "http://127.0.0.1:$http_port/"
expect_exit "A5 HTTP with unknown Host is refused"        "52 56" -H "Host: evil.test" "http://127.0.0.1:$http_port/"
expect_exit "A6 HTTP for our Host is refused"             "52 56" -H "Host: new.thegreatestbooks.org" "http://127.0.0.1:$http_port/"
# nginx answers 421 itself when Host != SNI on a server with ssl_verify_client; no page is served.
expect_exit "A8 HTTPS correct SNI but foreign Host is refused" "52 56 92 http:421" -k --resolve "$music:$https_port:127.0.0.1" -H "Host: evil.test" "https://$music:$https_port/"
if docker exec "$ctr" curl -sf -o /dev/null -H "Host: $music" http://localhost:80/up; then
  pass "A7 loopback healthcheck still passes"
else
  fail "A7 loopback healthcheck still passes" "curl -f from inside the container failed"
fi

echo "== run B: this host counts as Cloudflare (fixture snippets)"
run_nginx \
  -v "$work/snips/cloudflare-real-ip.conf:/etc/nginx/snippets/cloudflare-real-ip.conf:ro" \
  -v "$work/snips/cloudflare-geo.conf:/etc/nginx/snippets/cloudflare-geo.conf:ro"
expect_http "B1 HTTPS with the client cert reaches the upstream" 200 -k \
  --cert "$work/client.pem" --key "$work/client.key" \
  --resolve "$music:$https_port:127.0.0.1" -H "CF-Connecting-IP: 203.0.113.9" "https://$music:$https_port/"
if docker logs "$ctr" 2>/dev/null | grep -qE '^203\.0\.113\.9 .* cf=10\.99\.0\.1 verify=SUCCESS'; then
  pass "B2 access log shows the visitor IP, the peer as cf=, and verify=SUCCESS"
else
  fail "B2 access log shows the visitor IP, the peer as cf=, and verify=SUCCESS" "$(docker logs "$ctr" 2>&1 | grep -E '^[0-9.]+ ' | tail -3)"
fi
if grep -qE '^\s*ssl_verify_client\s+on\s*;' "$nginx_dir/snippets/ssl-params.conf"; then no_cert=400; else no_cert=200; fi
expect_http "B3 HTTPS without a client cert gets $no_cert (ssl_verify_client mode)" "$no_cert" -k \
  --resolve "$music:$https_port:127.0.0.1" "https://$music:$https_port/"
expect_http "B4 HTTP with forged X-Forwarded-Proto only redirects (proxy branch gone)" 301 \
  -H "Host: $music" -H "X-Forwarded-Proto: https" "http://127.0.0.1:$http_port/"
# B13-B15: the books hostnames. The apex reaches Rails. www and the pre-launch new. host
# answer with a redirect to the same path and query on the apex, and never reach Rails.
books="thegreatestbooks.org"
expect_http "B13 books apex reaches the upstream" 200 -k \
  --cert "$work/client.pem" --key "$work/client.key" \
  --resolve "$books:$https_port:127.0.0.1" -H "CF-Connecting-IP: 203.0.113.9" "https://$books:$https_port/"
n=14
for sub in www new; do
  got=$(curl -sk -o /dev/null -w '%{http_code} %{redirect_url}' --max-time 10 \
    --cert "$work/client.pem" --key "$work/client.key" \
    --resolve "$sub.$books:$https_port:127.0.0.1" "https://$sub.$books:$https_port/book/x?y=1")
  if [ "$got" = "301 https://$books/book/x?y=1" ]; then pass "B$n $sub.$books redirects to the apex, path and query kept"
  else fail "B$n $sub.$books redirects to the apex, path and query kept" "got [$got]"; fi
  n=$((n + 1))
done
expect_exit "B5 HTTPS with unknown SNI is still rejected" "35" -k --resolve "evil.test:$https_port:127.0.0.1" "https://evil.test:$https_port/"
expect_exit "B6 HTTP with unknown Host is still refused"  "52 56" -H "Host: evil.test" "http://127.0.0.1:$http_port/"
expect_exit "B7 HTTPS correct SNI but foreign Host is refused" "52 56 92 http:421" -k --resolve "$music:$https_port:127.0.0.1" -H "Host: evil.test" "https://$music:$https_port/"
# B9/B10: what Rails receives. curl talks to port $https_port, so its Host header carries
# ":$https_port"; Rails must see the bare server name. X-Forwarded-For must end with the
# real_ip visitor -- the entry Rails' RemoteIp settles on (web-app VisitorIp) -- even when
# the client forged one in front of it, and a client Forwarded header (which Rack would
# prefer) must be stripped. So must Client-IP: when it is not in X-Forwarded-For, Rails'
# RemoteIp raises IpSpoofAttackError and the request is a 500.
echo_body=$(curl -sk --max-time 10 --cert "$work/client.pem" --key "$work/client.key" \
  --resolve "$music:$https_port:127.0.0.1" -H "CF-Connecting-IP: 203.0.113.9" \
  -H "X-Forwarded-For: 198.51.100.66" -H "Forwarded: for=198.51.100.77" \
  -H "Client-IP: 198.51.100.88" "https://$music:$https_port/")
if [[ "$echo_body" == "host=$music xfh=$music "* ]]; then pass "B9 upstream Host and X-Forwarded-Host are the bare server name"
else fail "B9 upstream Host and X-Forwarded-Host are the bare server name" "got [$echo_body]"; fi
if [[ "$echo_body" == *" xff=198.51.100.66, 203.0.113.9 fwd="* ]]; then pass "B10 X-Forwarded-For ends with the real_ip visitor"
else fail "B10 X-Forwarded-For ends with the real_ip visitor" "got [$echo_body]"; fi
if [[ "$echo_body" == *" fwd= cip="* ]]; then pass "B11 a client Forwarded header never reaches Rails"
else fail "B11 a client Forwarded header never reaches Rails" "got [$echo_body]"; fi
if [[ "$echo_body" == *" cip=" ]]; then pass "B12 a client Client-IP header never reaches Rails"
else fail "B12 a client Client-IP header never reaches Rails" "got [$echo_body]"; fi
# B8: per-visitor rate limiting (nginx.conf). One visitor (CF-Connecting-IP 203.0.113.50)
# far over 90 r/s + burst 200 gets 429s. Straight after, a different visitor (.51) arriving
# through the same peer (10.99.0.1) sends 150 requests and every one must be 200. Per-visitor
# key: .51 has a fresh bucket and 150 <= burst 200, so all are admitted. Shared-edge key: the
# bucket is full when the burst ends and refills at 90 r/s, so 150 free slots would take ~1.6 s
# and most of the 150 get 429. No timing window to hit. The client cert keeps this valid
# whether ssl_verify_client is optional or on.
b8_curl=(-sk -Z --max-time 60 --cert "$work/client.pem" --key "$work/client.key"
  --resolve "$music:$https_port:127.0.0.1" -o /dev/null -w '%{http_code}\n')
burst_codes=$(curl "${b8_curl[@]}" --parallel-max 100 -H "CF-Connecting-IP: 203.0.113.50" \
  "https://$music:$https_port/?n=[1-1000]")
limited=$(printf '%s\n' "$burst_codes" | grep -c '^429$')
if [ "$limited" -gt 0 ]; then pass "B8a one visitor over the limit gets 429 ($limited of 1000)"
else fail "B8a one visitor over the limit gets 429" "no 429 in 1000 requests: $(printf '%s\n' "$burst_codes" | sort | uniq -c | tr '\n' ' ')"; fi
other_codes=$(curl "${b8_curl[@]}" --parallel-max 50 -H "CF-Connecting-IP: 203.0.113.51" \
  "https://$music:$https_port/?n=[1-150]")
other_total=$(printf '%s\n' "$other_codes" | grep -c .)
other_bad=$(printf '%s\n' "$other_codes" | grep -vc '^200$')
if [ "$other_total" -eq 150 ] && [ "$other_bad" -eq 0 ]; then pass "B8b another visitor through the same edge is unaffected (150 of 150 http 200)"
else fail "B8b another visitor through the same edge is unaffected" "$other_bad non-200 of $other_total: $(printf '%s\n' "$other_codes" | sort | uniq -c | tr '\n' ' ')"; fi

echo "== run C: the /__/auth sign-in proxy (run B snippets, upstream name pointed at stubs)"
cf_snips=(-v "$work/snips/cloudflare-real-ip.conf:/etc/nginx/snippets/cloudflare-real-ip.conf:ro"
  -v "$work/snips/cloudflare-geo.conf:/etc/nginx/snippets/cloudflare-geo.conf:ro")
# Every run C request carries a visitor's cookie and bearer token, which must stop at nginx.
auth_req=(-sk --max-time 20 --cert "$work/client.pem" --key "$work/client.key"
  --resolve "$music:$https_port:127.0.0.1"
  -H "Cookie: probe_cookie=c00k1e" -H "Authorization: Bearer probe-t0ken")
auth_url="https://$music:$https_port/__/auth/handler"

# C1: an upstream certificate nobody signed is refused, and the refusal is the verification.
run_nginx "${cf_snips[@]}" --add-host "$auth_host:10.99.0.50"
if out=$(docker exec "$ctr" nginx -t 2>&1); then pass "C0 nginx -t passes on the rendered site config"
else fail "C0 nginx -t passes on the rendered site config" "$out"; fi
code=$(curl "${auth_req[@]}" -o /dev/null -w '%{http_code}' "$auth_url")
if [ "$code" = "502" ]; then pass "C1 a self-signed sign-in upstream is refused (http $code)"
else fail "C1 a self-signed sign-in upstream is refused" "http $code; expected 502"; fi
if docker logs "$ctr" 2>&1 | grep -q 'upstream SSL certificate verify error'; then
  pass "C2 the error log names the failed upstream certificate verification"
else fail "C2 the error log names the failed upstream certificate verification" "$(docker logs "$ctr" 2>&1 | grep -i error | tail -2)"; fi

# C3-C7: an upstream whose certificate chains to a CA in the trust bundle is accepted. The
# bundle is the image's own with the test CA appended, mounted where the snippet looks.
bundle_path=$(sed -nE 's/^[[:space:]]*proxy_ssl_trusted_certificate[[:space:]]+([^;]+);.*/\1/p' "$auth_snippet")
# No path in the snippet means nginx does not verify, so C1 has already failed; mount the
# copy at the Debian default so the remaining probes still run and show the forwarded headers.
: "${bundle_path:=/etc/ssl/certs/ca-certificates.crt}"
docker run --rm --entrypoint cat "$image" /etc/ssl/certs/ca-certificates.crt > "$work/bundle.crt"
cat "$work/upstream-ca.pem" >> "$work/bundle.crt"
run_nginx "${cf_snips[@]}" --add-host "$auth_host:10.99.0.51" -v "$work/bundle.crt:$bundle_path:ro"
auth_body=$(curl "${auth_req[@]}" -w '\nstatus=%{http_code}' "$auth_url")
if [[ "$auth_body" == *"status=200" ]]; then pass "C3 a sign-in upstream signed by a trusted CA is accepted (http 200)"
else fail "C3 a sign-in upstream signed by a trusted CA is accepted" "got [$auth_body]"; fi
if [[ "$auth_body" == "host=$auth_host "* ]]; then pass "C4 the upstream sees its own name as Host"
else fail "C4 the upstream sees its own name as Host" "got [$auth_body]"; fi
if [[ "$auth_body" == *" sni=$auth_host "* ]]; then pass "C5 nginx sends the upstream name as SNI"
else fail "C5 nginx sends the upstream name as SNI" "got [$auth_body]"; fi
if [[ "$auth_body" == *" cookie= "* ]]; then pass "C6 the visitor's Cookie header is not forwarded"
else fail "C6 the visitor's Cookie header is not forwarded" "got [$auth_body]"; fi
if [[ "$auth_body" == *" authorization="$'\n'* ]]; then pass "C7 the visitor's Authorization header is not forwarded"
else fail "C7 the visitor's Authorization header is not forwarded" "got [$auth_body]"; fi

# C8: no stub, no bundle copy. The real upstream answers the handler through nginx the way it
# answers it directly (200 text/html), which proves the image's bundle path and the verify
# depth against the live certificate chain. One ordinary request to the sign-in host.
run_nginx "${cf_snips[@]}"
real=$(curl "${auth_req[@]}" -o /dev/null -w '%{http_code} %{content_type}' "$auth_url")
if [[ "$real" == "200 text/html"* ]]; then pass "C8 the real sign-in upstream answers through nginx ($real)"
else fail "C8 the real sign-in upstream answers through nginx" "got [$real]; expected 200 text/html; $(docker logs "$ctr" 2>&1 | grep -i error | tail -2)"; fi

echo
if [ "$failures" -eq 0 ]; then echo "all lockdown probes passed"; else echo "$failures lockdown probe(s) failed"; exit 1; fi
