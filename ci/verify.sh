#!/usr/bin/env bash
# Checks that wisecow answers over HTTPS with a certificate from our cert-manager CA,
# and that plain HTTP is redirected to HTTPS.
# Usage: ci/verify.sh [host] [ingress address]
set -euo pipefail

HOST=${1:-wisecow.local}
ADDR=${2:-127.0.0.1}
CA_FILE=$(mktemp)
BODY=$(mktemp)

kubectl -n cert-manager get secret wisecow-root-ca -o jsonpath='{.data.ca\.crt}' | base64 -d > "$CA_FILE"

echo "== HTTPS request to https://${HOST} (certificate checked against the wisecow CA, no -k)"
ok=0
for attempt in $(seq 1 20); do
    if curl -sS --fail --max-time 10 --cacert "$CA_FILE" --resolve "${HOST}:443:${ADDR}" "https://${HOST}/" -o "$BODY"; then
        ok=1
        break
    fi
    echo "attempt ${attempt} failed, retrying"
    sleep 3
done
if (( ok == 0 )); then
    echo "FAIL: no HTTPS response from ${HOST}"
    exit 1
fi
cat "$BODY"
if ! grep -qF '(oo)' "$BODY"; then
    echo "FAIL: the response has no cow in it"
    exit 1
fi
echo "PASS: wisecow answered over HTTPS"

echo "== Web page for a browser, through the ingress"
PAGE=$(mktemp)
curl -sS --fail --max-time 10 --retry 10 --retry-delay 2 --retry-all-errors --cacert "$CA_FILE" --resolve "${HOST}:443:${ADDR}" \
    -A 'Mozilla/5.0 (wisecow verify)' "https://${HOST}/" -o "$PAGE"
if ! grep -qF '<!DOCTYPE html>' "$PAGE"; then
    echo "FAIL: a browser did not get the web page"
    exit 1
fi
pod=$(sed -n 's/.*data-pod="\([^"]*\)".*/\1/p' "$PAGE" | head -n 1)
proto=$(sed -n 's/.*data-proto="\([^"]*\)".*/\1/p' "$PAGE" | head -n 1)
echo "the page says: pod=${pod:-none} connection=${proto:-none}"
if [[ -z $pod ]] || ! kubectl -n wisecow get pod "$pod" -o name; then
    echo "FAIL: the page does not name a running wisecow pod"
    exit 1
fi
if [[ $proto != https ]]; then
    echo "FAIL: the app did not see the request as HTTPS (X-Forwarded-Proto from the ingress)"
    exit 1
fi
echo "PASS: the page was served by pod ${pod} and knows the visitor came over HTTPS"

echo "== Certificate served for ${HOST}"
echo | openssl s_client -connect "${ADDR}:443" -servername "$HOST" 2>/dev/null \
    | openssl x509 -noout -subject -issuer -dates -ext subjectAltName

echo "== Plain HTTP request to http://${HOST}"
result=$(curl -sS -o /dev/null -w '%{http_code} %{redirect_url}' --resolve "${HOST}:80:${ADDR}" "http://${HOST}/")
echo "HTTP answer: ${result}"
case "$result" in
    30[178]\ https://*) echo "PASS: HTTP is redirected to HTTPS" ;;
    *) echo "FAIL: expected a redirect to https"; exit 1 ;;
esac
