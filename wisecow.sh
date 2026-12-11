#!/usr/bin/env bash
#
# Wisecow: a web server that answers with a random fortune said by a cow.
#
# Based on nyrahul/wisecow (Apache 2.0). The serving loop is the upstream design: a named
# pipe and `nc -lN`, one request at a time. This version adds a web page (web/index.html),
# a plain text answer for curl and wget, a choice of cows, and a panel that shows which
# Kubernetes pod answered.

SRVPORT=${SRVPORT:-4499}
RSPFILE=${RSPFILE:-response}
WEB_DIR=${WEB_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/web}
REPO_URL=${REPO_URL:-https://github.com/harshgupta170704/wisecow-k8s}

# The only names that ever reach `cowsay -f`.
COWS=(default tux dragon stegosaurus turtle sheep koala moose)

# The page needs nothing but its own inline CSS and a data: icon: no scripts, no outside requests.
CSP="default-src 'none'; style-src 'unsafe-inline'; img-src data:; base-uri 'none'; form-action 'none'; frame-ancestors 'none'"

NOT_FOUND_HTML='<!DOCTYPE html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><title>Not found</title></head><body style="margin:0;padding:15vh 24px;font:18px/1.5 system-ui,sans-serif;text-align:center"><p>No cow lives at this address.</p><p><a href="/">Back to the cow</a></p></body></html>'

# Bash 5.2 reads an unquoted & in ${var//pattern/replacement} as "the matched text".
# The replacements below are quoted anyway; this keeps older and newer bash alike.
shopt -u patsub_replacement 2>/dev/null || true

TEMPLATE_HTML=

html_escape() {
	local s=$1
	s=${s//&/'&amp;'}
	s=${s//</'&lt;'}
	s=${s//>/'&gt;'}
	s=${s//\"/'&quot;'}
	s=${s//\'/'&#39;'}
	printf '%s' "$s"
}

is_known_cow() {
	local c
	for c in "${COWS[@]}"; do
		[[ $c == "$1" ]] && return 0
	done
	return 1
}

cow_label() {
	case $1 in
		default) printf 'Cow' ;;
		*) printf '%s' "${1^}" ;;
	esac
}

# Reads the request line and the few headers the page uses.
read_request() {
	REQ_METHOD='' REQ_TARGET='' REQ_UA='' REQ_HOST='' REQ_PROTO=''
	local line name value rest
	IFS= read -r -t 5 line || true
	line=${line%$'\r'}
	if [[ -n $line ]]; then
		REQ_METHOD=${line%% *}
		rest=${line#* }
		REQ_TARGET=${rest%% *}
	fi
	while IFS= read -r -t 2 line; do
		line=${line%$'\r'}
		[[ -z $line ]] && break
		name=${line%%:*}
		value=${line#*:}
		value=${value#"${value%%[![:space:]]*}"}
		case ${name,,} in
			user-agent) REQ_UA=$value ;;
			host) REQ_HOST=$value ;;
			x-forwarded-proto) REQ_PROTO=${value,,} ;;
		esac
	done
}

# Every request has to write exactly one response into the pipe: `cat` waits on it.
respond() {
	local status=$1 type=$2 body=$3 length
	length=$(printf '%s' "$body" | wc -c)
	{
		printf 'HTTP/1.1 %s\r\n' "$status"
		printf 'Content-Type: %s\r\n' "$type"
		printf 'Content-Length: %s\r\n' "${length//[^0-9]/}"
		printf 'Cache-Control: no-store\r\n'
		printf 'X-Content-Type-Options: nosniff\r\n'
		printf 'Referrer-Policy: no-referrer\r\n'
		printf 'Content-Security-Policy: %s\r\n' "$CSP"
		printf 'Connection: close\r\n\r\n'
		printf '%s' "$body"
	} > "$RSPFILE"
}

# Splits fortune output into the saying and its attribution ("-- Mark Twain"). fortune wraps
# its text at about 70 columns; long lines are joined so the page can reflow them, short
# lines (poems, dialogue) keep their breaks. Output: saying, a \036 byte, attribution.
shape_fortune() {
	awk '
	{ sub(/[ \t]+$/, ""); line[++n] = $0 }
	END {
		while (n > 0 && line[n] == "") n--
		k = 0
		for (i = n; i >= 1; i--) {
			if (line[i] ~ /^[ \t]*--[ \t]/) { k = i; break }
			if (line[i] == "" || line[i] !~ /^[ \t]/) break
		}
		by = ""
		if (k > 0) {
			for (i = k; i <= n; i++) {
				t = line[i]; sub(/^[ \t]+/, "", t)
				by = (by == "") ? t : by " " t
			}
			sub(/^--[ \t]*/, "", by)
		}
		last = (k > 0) ? k - 1 : n
		out = ""; prev = ""
		for (i = 1; i <= last; i++) {
			t = line[i]; sub(/^[ \t]+/, "", t)
			if (t == "") {
				if (out != "" && out !~ /\n\n$/) out = out "\n\n"
				prev = ""
				continue
			}
			if (out == "" || prev == "") out = out t
			else if (length(prev) >= 45 && line[i] !~ /^[ \t]/) out = out " " t
			else out = out "\n" t
			prev = line[i]
		}
		sub(/\n+$/, "", out)
		printf "%s\036%s", out, by
	}'
}

# cowsay draws its own speech bubble. The page draws a bigger one, so keep only the cow.
draw_cow() {
	local art
	art=$(cowsay -f "$1" x 2>/dev/null) || return 1
	printf '%s\n' "$art" | tail -n +4
}

render_page() {
	local mod=$1 cow=$2
	local shaped saying by by_html art cols size

	shaped=$(printf '%s\n' "$mod" | shape_fortune)
	saying=${shaped%%$'\036'*}
	by=${shaped#*$'\036'}
	[[ $shaped == *$'\036'* ]] || by=
	[[ -n $saying ]] || saying=$mod
	by_html=
	[[ -n $by ]] && by_html="<p class=\"by\">$(html_escape "$by")</p>"

	if ! art=$(draw_cow "$cow") || [[ -z $art ]]; then
		cow=default
		art=$(draw_cow default)
	fi
	cols=$(printf '%s\n' "$art" | awk '{ if (length($0) > m) m = length($0) } END { print m + 0 }')

	size=big
	(( ${#saying} > 90 )) && size=mid
	(( ${#saying} > 220 )) && size=small

	# Which pod answered. POD_NAME, POD_NAMESPACE, POD_IP and NODE_NAME come from the
	# Kubernetes downward API (k8s/deployment.yaml); outside Kubernetes they are empty.
	local pod=${POD_NAME:-${HOSTNAME:-unknown}}
	local headline note node ns ip
	if [[ -n ${POD_NAMESPACE:-} ]]; then
		headline="This fortune came from pod <code>$(html_escape "$pod")</code>"
		note="The wisecow Service spreads requests across its replicas, so a refresh can land on a different pod."
		node=$(html_escape "${NODE_NAME:-unknown}")
		ns=$(html_escape "$POD_NAMESPACE")
		ip=$(html_escape "${POD_IP:-unknown}")
	else
		headline="This fortune came from container <code>$(html_escape "$pod")</code>"
		note="This copy is not running on Kubernetes, so there is no node, namespace or pod IP to show."
		node="not on Kubernetes"
		ns="not on Kubernetes"
		ip="not on Kubernetes"
	fi

	local version=${APP_VERSION:-dev} image
	if [[ $version =~ ^[0-9a-f]{40}$ ]]; then
		image="<a href=\"$(html_escape "$REPO_URL")/commit/$version\">${version:0:7}</a>"
	else
		image="$(html_escape "$version") (local build)"
	fi

	local proto connection
	case $REQ_PROTO in
		https) proto=https; connection="HTTPS, TLS ends at the ingress" ;;
		http) proto=http; connection="HTTP through the ingress" ;;
		*) proto=direct; connection="HTTP, straight to the app" ;;
	esac

	local scheme=http curl_url="this address"
	[[ $proto == https ]] && scheme=https
	[[ $REQ_HOST =~ ^[A-Za-z0-9.-]+(:[0-9]+)?$ ]] && curl_url="$scheme://$REQ_HOST/"

	local chips='' c current
	for c in "${COWS[@]}"; do
		current=
		[[ $c == "$cow" ]] && current=' aria-current="page"'
		chips+="<li><a class=\"chip\" href=\"/?cow=$c\"$current>$(cow_label "$c")</a></li>"
	done

	# Fixed values first, text from the request and from fortune last, so nothing a
	# visitor or a fortune contains can be read as another {{placeholder}}.
	local page=$TEMPLATE_HTML
	page=${page//'{{REPO_URL}}'/"$(html_escape "$REPO_URL")"}
	page=${page//'{{POD}}'/"$(html_escape "$pod")"}
	page=${page//'{{PROTO}}'/"$proto"}
	page=${page//'{{HEADLINE}}'/"$headline"}
	page=${page//'{{NOTE}}'/"$note"}
	page=${page//'{{NODE}}'/"$node"}
	page=${page//'{{NAMESPACE}}'/"$ns"}
	page=${page//'{{POD_IP}}'/"$ip"}
	page=${page//'{{IMAGE}}'/"$image"}
	page=${page//'{{CONNECTION}}'/"$connection"}
	page=${page//'{{SIZE}}'/"$size"}
	page=${page//'{{COW}}'/"$cow"}
	page=${page//'{{COW_LABEL}}'/"$(cow_label "$cow")"}
	page=${page//'{{COW_COLS}}'/"$cols"}
	page=${page//'{{CHIPS}}'/"$chips"}
	page=${page//'{{CURL_URL}}'/"$(html_escape "$curl_url")"}
	page=${page//'{{COW_ART}}'/"$(html_escape "$art")"}
	page=${page//'{{BY}}'/"$by_html"}
	page=${page//'{{SAYING}}'/"$(html_escape "$saying")"}
	printf '%s' "$page"
}

handleRequest() {
	read_request

	local path=${REQ_TARGET%%\?*} query=
	[[ $REQ_TARGET == *\?* ]] && query=${REQ_TARGET#*\?}

	local cow=default re_cow='(^|&)cow=([a-z]+)(&|$)' re_text='(^|&)format=text(&|$)'
	if [[ $query =~ $re_cow ]] && is_known_cow "${BASH_REMATCH[2]}"; then
		cow=${BASH_REMATCH[2]}
	fi

	if [[ -n $REQ_METHOD ]]; then
		printf '%s %s %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "${REQ_METHOD//[^A-Z]/}" "${REQ_TARGET//[^[:graph:]]/?}"
	fi

	case $path in
		/) ;;
		/favicon.ico) respond "204 No Content" "text/plain; charset=utf-8" ""; return ;;
		"") respond "400 Bad Request" "text/plain; charset=utf-8" "Bad request"$'\n'; return ;;
		*) respond "404 Not Found" "text/html; charset=utf-8" "$NOT_FOUND_HTML"; return ;;
	esac

	local mod
	mod=$(fortune 2>/dev/null | tr -d '\000-\010\013-\037\177')
	[[ -n $mod ]] || mod="Moo."

	local ua=${REQ_UA,,}
	if [[ $ua == curl/* || $ua == wget/* || $ua == httpie/* || $query =~ $re_text ]]; then
		local text
		text=$(printf '%s\n' "$mod" | cowsay -f "$cow" 2>/dev/null) || text=$(printf '%s\n' "$mod" | cowsay)
		respond "200 OK" "text/plain; charset=utf-8" "$text"$'\n'
		return
	fi

	respond "200 OK" "text/html; charset=utf-8" "$(render_page "$mod" "$cow")"
}

prerequisites() {
	local cmd
	for cmd in cowsay fortune nc; do
		command -v "$cmd" >/dev/null 2>&1 || {
			echo "Install prerequisites: $cmd is missing."
			exit 1
		}
	done
	[[ -r $WEB_DIR/index.html ]] || {
		echo "Page template not found: $WEB_DIR/index.html"
		exit 1
	}
}

load_template() {
	TEMPLATE_HTML=$(<"$WEB_DIR/index.html")
}

main() {
	prerequisites
	load_template
	rm -f "$RSPFILE"
	mkfifo "$RSPFILE"
	echo "Wisdom served on port=$SRVPORT..."

	while true; do
		# shellcheck disable=SC2002  # nc must not open the pipe itself: it would block before listening
		cat "$RSPFILE" | nc -lN "$SRVPORT" | handleRequest
		sleep 0.01
	done
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
	main "$@"
fi
