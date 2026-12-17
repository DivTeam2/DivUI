#!/bin/sh
# DivUI - web interface for Diversion (Asuswrt-Merlin Addons API)
# Usage: divui.sh install | uninstall | mount | service_event <type> <event> | status
VERSION="4.3.3"
ADDON="divui"
ADDON_DIR="/jffs/addons/$ADDON"
PAGE_SRC="$ADDON_DIR/divui.asp"
LOCK="/tmp/$ADDON.lock"
REQ="/tmp/$ADDON.req"
DIV_DIR="/opt/share/diversion"
LOGF="/opt/var/log/dnsmasq.log"
DNSCONF="/etc/dnsmasq.conf"
MARK="DIVUI-PAGE-MARKER"
DATA="/opt/share/divui"
CATALOG="$ADDON_DIR/catalog.txt"
CUSTOM="$ADDON_DIR/custom.txt"
ENABLED="$ADDON_DIR/enabled.txt"
SCHED="$ADDON_DIR/schedule"
UPFLAG="/tmp/divui.updating"
SVC_FILE="$ADDON_DIR/services.txt"
SVC_ON="$ADDON_DIR/services_on.txt"

[ -f /usr/sbin/helper.sh ] && . /usr/sbin/helper.sh
# Optional overrides: ALLOW= DENY= WC= LOGF= DIV_DIR=
[ -f "$ADDON_DIR/paths.conf" ] && . "$ADDON_DIR/paths.conf"

log() { logger -t "$ADDON" "$*" 2>/dev/null; }

web_dir() {
	if [ -d /www/ext ] || [ -L /www/ext ]; then echo "/www/ext/$ADDON"; else echo "/www/user/$ADDON"; fi
}
WEB=$(web_dir)

lock() {
	i=0
	while ! mkdir "$LOCK" 2>/dev/null; do
		# the DivUI run that held the lock has ended without releasing it: take it over
		lp=$(cat "$LOCK/pid" 2> /dev/null)
		if [ -n "$lp" ] && ! kill -0 "$lp" 2> /dev/null; then rm -rf "$LOCK"; continue; fi
		i=$((i + 1)); [ "$i" -ge 60 ] && rm -rf "$LOCK"
		sleep 1
	done
	echo $$ > "$LOCK/pid"
}
unlock() { rm -rf "$LOCK"; }

# ---------- detection ----------
find_file() {
	for n in "$@"; do
		for d in "$DIV_DIR/list" "$DIV_DIR"; do
			[ -f "$d/$n" ] && { echo "$d/$n"; return 0; }
		done
	done
	return 1
}
detect() {
	BL_CONF=$(find_file blockinglist.conf); AL_CONF=$(find_file allowlist.conf); DL_CONF=$(find_file denylist.conf)
	DIV6=""; [ -n "$BL_CONF" ] && DIV6=1
	[ -n "$ALLOW" ] || ALLOW=$(find_file allowlist whitelist)
	[ -n "$DENY" ] || DENY=$(find_file denylist blacklist)
	[ -n "$WC" ] || WC=$(find_file wc_denylist wc_blacklist wildcard_denylist)
}
list_path() {
	case "$1" in allow) echo "$ALLOW" ;; deny) echo "$DENY" ;; wc) echo "$WC" ;; esac
}
# Hosts files dnsmasq is actually using from Diversion
# /opt is usually a link to the USB drive, so dnsmasq.conf may use the real path
realp() { readlink -f "$1" 2> /dev/null || echo "$1"; }
active_hosts() {
	rd=$(realp "$DIV_DIR")
	grep -h '^[[:space:]]*addn-hosts=' "$DNSCONF" 2> /dev/null | cut -d= -f2- | tr -d '\r' |
		while read -r f; do
			case "$f" in *divui*) continue ;; esac
			case "$f" in "$DIV_DIR"/* | "$rd"/* | */diversion/* | */Diversion/*) echo "$f" ;; esac
		done
}
same_file() { [ -n "$1" ] && [ -n "$2" ] && [ "$(realp "$1")" = "$(realp "$2")" ]; }
# Diversion 6+: rule files loaded with conf-file= (server=/domain/ blocks, server=/domain/# allows)
div_confs() {
	rd=$(realp "$DIV_DIR")
	grep -h '^[[:space:]]*conf-file=' "$DNSCONF" 2> /dev/null | cut -d= -f2- | tr -d '\r' |
		while read -r f; do
			case "$f" in *divui*) continue ;; esac
			case "$f" in "$DIV_DIR"/* | "$rd"/* | */diversion/* | */Diversion/*) echo "$f" ;; esac
		done
}
div6_active() { div_confs | grep -q 'blockinglist\.conf$'; }
deny_is_active() {
	[ -n "$DENY" ] || return 1
	for h in $(active_hosts); do same_file "$h" "$DENY" && return 0; done
	return 1
}
div_version() {
	for f in /opt/bin/diversion "$DIV_DIR/file/diversion.div" "$DIV_DIR/.conf/diversion.conf"; do
		[ -f "$f" ] || continue
		v=$(grep -m1 -oE '(thisVERSION|VERSION)="?[0-9][0-9.]*' "$f" 2>/dev/null | grep -oE '[0-9][0-9.]*$')
		[ -n "$v" ] && { echo "$v"; return; }
	done
	echo "unknown"
}
rebuild_cmd() {
	cru l 2>/dev/null | grep -i diversion | grep -iE 'update-?bl' | head -n 1 |
		sed -r 's/^([^ ]+ +){5}//; s/ *#[^#]*#$//'
}

# ---------- list helpers ----------
# print bare domains (handles "domain" and "0.0.0.0 domain" lines)
list_domains() {
	[ -f "$1" ] || return 0
	awk '!/^[[:space:]]*(#|$)/ { if ($1 ~ /^[0-9a-fA-F.:]+$/ && $1 ~ /[.:]/ && NF >= 2) print tolower($2); else print tolower($1) }' "$1"
}
# echo the IP prefix if the file is in hosts format, else nothing
list_prefix() {
	[ -f "$1" ] || return 0
	awk '!/^[[:space:]]*(#|$)/ { n++; if ($1 ~ /^[0-9a-fA-F.:]+$/ && $1 ~ /[.:]/ && NF >= 2) { h++; ip = $1 } }
		END { if (n > 0 && h * 2 >= n) print ip }' "$1"
}
ensure_nl() {
	[ -s "$1" ] || return 0
	[ "$(tail -c 1 "$1" | wc -l | tr -d ' ')" = "0" ] && echo >> "$1"
}
valid_domain() {
	d=$1
	[ -n "$d" ] || return 1
	[ "${#d}" -le 253 ] || return 1
	case "$d" in
		*[!a-z0-9._-]*) return 1 ;;
		.* | *. | *..* | -* | *-) return 1 ;;
		*.*) return 0 ;;
	esac
	return 1
}
re_esc() { printf '%s' "$1" | sed 's/[.]/\\./g'; }
in_file() { list_domains "$1" | grep -Fxq "$2"; }
# remove domains (one per line in $1) from every active Diversion hosts file except the denylist
purge_from_hosts() {
	[ -s "$1" ] || return 0
	for h in $(active_hosts); do
		same_file "$h" "$DENY" && continue
		[ -f "$h" ] || continue
		awk 'NR == FNR { rm[$0] = 1; next }
			/^[[:space:]]*#/ || NF < 2 { print; next }
			{ out = $1; k = 0; for (i = 2; i <= NF; i++) if (!(tolower($i) in rm)) { out = out " " $i; k++ } if (k > 0) print out }' \
			"$1" "$h" > "$h.divui" && cat "$h.divui" > "$h"
		rm -f "$h.divui"
	done
}
cnt() { n=$(grep -c "$1" "$2" 2> /dev/null); echo "${n:-0}"; }
# ---------- 2.7.2: DNS cache size ----------
dns_cache_now() { grep -m1 '^[[:space:]]*cache-size=' "$DNSCONF" 2> /dev/null | cut -d= -f2 | tr -cd '0-9'; }
do_cache() {
	v=$(echo "$1" | tr -cd '0-9')
	case "$v" in
		0) rm -f "$CACHEF" ;;
		1500 | 4096 | 8192 | 10000) echo "$v" > "$CACHEF" ;;
		*) OK=false; MSG="Choose 1500, 4096, 8192 or 10000."; return ;;
	esac
	if restart_dns; then
		now=$(dns_cache_now)
		if [ "$v" = 0 ]; then MSG="DNS cache back to the firmware default (${now:-unknown} entries)."
		else MSG="DNS cache set to ${now:-$v} entries."; fi
	fi
}
# asks dnsmasq for its statistics (SIGUSR1 writes them to its log); prints "size reused forwarded local"
dns_cache_stats() {
	p=$(main_pid); [ -n "$p" ] || return 1
	lf=$(log_file); [ -n "$lf" ] && [ -f "$lf" ] || lf="$LOGF"; [ -f "$lf" ] || lf=/tmp/syslog.log
	[ -f "$lf" ] || return 1
	kill -USR1 "$p" 2> /dev/null || return 1
	sleep 1
	tail -n 200 "$lf" | awk '
	/cache size [0-9]+, [0-9]+\/[0-9]+ cache insertions re-used/ { for (i = 1; i <= NF; i++) { if ($i == "size") sz = $(i + 1); if ($i ~ /^[0-9]+\/[0-9]+$/) ru = $i } }
	/queries forwarded [0-9]+, queries answered locally [0-9]+/ { for (i = 1; i <= NF; i++) { if ($i == "forwarded") fw = $(i + 1); if ($i == "locally") lo = $(i + 1) } }
	END { gsub(/,/, "", sz); gsub(/,/, "", fw); if (sz != "") print sz " " ru " " fw " " lo }'
}

# ---------- 2.8: main dnsmasq vs DivUI's per-device DNS instances ----------
main_running() {
	pl=$(pidof dnsmasq 2> /dev/null) || return 1
	[ -z "$pl" ] && return 0
	for p in $pl; do grep -q divui-prof "/proc/$p/cmdline" 2> /dev/null || return 0; done
	return 1
}
main_pid() { for p in $(pidof dnsmasq 2> /dev/null); do grep -q divui-prof "/proc/$p/cmdline" 2> /dev/null || { echo "$p"; return 0; }; done; return 1; }
lan_ip() { nvram get lan_ipaddr 2> /dev/null; }

# ---------- 2.8: query logging ----------
# count  (default): lookups go to a small file in RAM, counted every 5 minutes, then thrown away
# off    : no query logging (no counters)
# always : full log on the USB drive (Live log, Activity)
# a full log can also be switched on for one hour from any mode
LOGMF="$ADDON_DIR/logmode"
LOGON=/tmp/divui.logon
QLOG=/tmp/divui-q.log
CNTF="$DATA/counts"
log_mode() { m=$(cat "$LOGMF" 2> /dev/null); case "$m" in off | always) echo "$m" ;; *) echo count ;; esac; }
log_until() { u=$(cat "$LOGON" 2> /dev/null); case "$u" in '' | *[!0-9]*) echo 0 ;; *) echo "$u" ;; esac; }
full_want() { [ "$(log_mode)" = always ] && return 0; [ "$(log_until)" -gt "$(date +%s)" ]; }
log_want_state() { if full_want; then echo full; elif [ "$(log_mode)" = count ]; then echo count; else echo off; fi; }
log_state() { # what dnsmasq runs with now
	grep -q '^[[:space:]]*log-queries' "$DNSCONF" 2> /dev/null || { echo off; return; }
	if grep -q '^[[:space:]]*log-facility=.*divui-q\.log' "$DNSCONF" 2> /dev/null; then echo count; else echo full; fi
}
log_active() { [ "$(log_state)" = full ]; }
log_file() { f=$(grep -m1 '^[[:space:]]*log-facility=' "$DNSCONF" 2> /dev/null | cut -d= -f2); [ -n "$f" ] && echo "$f"; }
do_logmode() { # hour|always|count|off
	case "$1" in
		hour) echo $(($(date +%s) + 3600)) > "$LOGON" ;;
		always | count | off) echo "$1" > "$LOGMF"; rm -f "$LOGON" ;;
		*) OK=false; MSG="Unknown logging choice."; return ;;
	esac
	count_tick
	[ "$(log_want_state)" != "$(log_state)" ] && { restart_dns || return; }
	if [ "$(log_want_state)" != "$(log_state)" ]; then OK=false; MSG="The DNS server did not take the new logging setting."; return; fi
	case "$1" in
		hour) MSG="Full query log is on for the next hour." ;;
		always) MSG="Full query log is always on." ;;
		count) MSG="Counting blocked lookups only (kept in memory, not on the USB drive)." ;;
		*) MSG="Query logging is off. Counters are paused." ;;
	esac
}
# add up blocked and total lookups since the last count, overall and per device
CLOCK=/tmp/divui.clock
STATD="$DATA/stats"
count_tick() {
	[ "$(log_state)" = off ] && return 0
	mkdir "$CLOCK" 2> /dev/null || return 0
	: > /tmp/divui.cm; : > /tmp/divui.cp
	# main DNS log
	f=$(log_file)
	if [ -n "$f" ] && [ -f "$f" ]; then
		if [ "$f" = "$QLOG" ]; then
			mv -f "$f" "$f.c"; p=$(main_pid); [ -n "$p" ] && kill -USR2 "$p" 2> /dev/null; sleep 1
			cat "$f.c" > /tmp/divui.cm; rm -f "$f.c"
		else
			sz=$(log_size "$f"); off=$(cat /tmp/divui.qoff 2> /dev/null); of=$(cat /tmp/divui.qofff 2> /dev/null)
			case "$off" in '' | *[!0-9]*) off=$sz ;; esac
			[ "$of" != "$f" ] && off=$sz
			[ "$sz" -lt "$off" ] && off=0
			echo "$sz" > /tmp/divui.qoff; echo "$f" > /tmp/divui.qofff
			tail -c +"$((off + 1))" "$f" > /tmp/divui.cm 2> /dev/null
		fi
	fi
	# Strict / Focus / paused-device DNS logs (they carry the real device address)
	for pf in strict focus open; do
		pq=$(prof_qlog "$pf"); [ -f "$pq" ] || continue
		mv -f "$pq" "$pq.c"; pp=$(cat "$(prof_pidf "$pf")" 2> /dev/null); [ -n "$pp" ] && kill -USR2 "$pp" 2> /dev/null
		cat "$pq.c" >> /tmp/divui.cp; rm -f "$pq.c"
	done
	# address -> device (MAC) map
	{ awk '{ print $3, toupper($2) }' /var/lib/misc/dnsmasq.leases 2> /dev/null; awk 'NR > 1 && $4 != "00:00:00:00:00:00" { print $1, toupper($4) }' /proc/net/arp 2> /dev/null; } > /tmp/divui.ipm
	mkdir -p "$STATD"; day=$(date +%Y%m%d)
	# one pass: totals (main log), and per device (main log except the router itself, plus the profile logs)
	awk -v MF=/tmp/divui.cp -v DF="/tmp/divui.cd" -v TF="/tmp/divui.ct" '
		FILENAME == "/tmp/divui.ipm" { mac[$1] = $2; next }
		{
			isp = (FILENAME == MF)
			if ($5 ~ /^query\[/) {
				c = $8; last[isp SUBSEP $6] = c
				if (!isp) q++
				if (c == "127.0.0.1" && !isp) next
				k = (c in mac) ? mac[c] : c
				dq[k]++; tq[k SUBSEP $6]++
				next
			}
			if ($(NF - 1) != "is") next
			if ($NF !~ /^(NXDOMAIN|NODATA|NODATA-IPv4|NODATA-IPv6|0\.0\.0\.0|::)$/) next
			blk = ($5 == "config" || substr($5, 1, 1) == "/")
			# profile DNS: an answer from the main DNS that is a block counts too
			if (isp && $5 == "reply" && $NF ~ /^(NXDOMAIN|0\.0\.0\.0)$/) blk = 1
			if (!blk) next
			if (!isp || $5 == "config") b++
			c = last[isp SUBSEP $6]
			if (c == "" || (c == "127.0.0.1" && !isp)) next
			k = (c in mac) ? mac[c] : c
			db[k]++; tb[k SUBSEP $6]++
		}
		END {
			printf "%d %d\n", b, q
			for (k in dq) printf "%s %d %d\n", k, dq[k], db[k] + 0 > DF
			for (k in db) if (!(k in dq)) printf "%s 0 %d\n", k, db[k] > DF
			for (k in tq) { split(k, z, SUBSEP); printf "%s|%s|%d|%d\n", z[1], z[2], tq[k], tb[k] + 0 > TF }
			for (k in tb) if (!(k in tq)) { split(k, z, SUBSEP); printf "%s|%s|0|%d\n", z[1], z[2], tb[k] > TF }
		}' /tmp/divui.ipm /tmp/divui.cm /tmp/divui.cp > /tmp/divui.ctot 2> /dev/null
	r=$(cat /tmp/divui.ctot 2> /dev/null)
	# merge into today's per-device files
	if [ -s /tmp/divui.cd ]; then
		cat "$STATD/d-$day" /tmp/divui.cd 2> /dev/null | awk '{ q[$1] += $2; b[$1] += $3 } END { for (k in q) print k, q[k], b[k] }' > "$STATD/d-$day.tmp" && mv -f "$STATD/d-$day.tmp" "$STATD/d-$day"
	fi
	if [ -s /tmp/divui.ct ]; then
		cat "$STATD/t-$day" /tmp/divui.ct 2> /dev/null | awk -F'|' '{ k = $1 "|" $2; q[k] += $3; b[k] += $4 } END { for (k in q) print k "|" q[k] "|" b[k] }' > "$STATD/t-$day.tmp" && mv -f "$STATD/t-$day.tmp" "$STATD/t-$day"
	fi
	# keep 8 days
	for x in d t; do ls -1 "$STATD"/$x-* 2> /dev/null | sort -r | sed '1,8d' | while read -r old; do rm -f "$old"; done; done
	rm -f /tmp/divui.cm /tmp/divui.cp /tmp/divui.cd /tmp/divui.ct /tmp/divui.ctot /tmp/divui.ipm
	cnt_add $r
	rmdir "$CLOCK"
}
cnt_add() { # blocked queries
	mkdir -p "$DATA"
	today=$(date +%Y%m%d); mon=$(date +%Y%m)
	d=""; db=0; dq=0; m=""; mb=0; mq=0
	[ -f "$CNTF" ] && read -r d db dq m mb mq < "$CNTF"
	if [ "$d" != "$today" ]; then
		[ -n "$d" ] && { echo "$d ${db:-0} ${dq:-0}" >> "$DATA/counts_daily"; tail -n 400 "$DATA/counts_daily" > "$DATA/counts_daily.tmp" && mv -f "$DATA/counts_daily.tmp" "$DATA/counts_daily"; }
		d=$today; db=0; dq=0
	fi
	[ "$m" != "$mon" ] && { m=$mon; mb=0; mq=0; }
	echo "$d $((${db:-0} + ${1:-0})) $((${dq:-0} + ${2:-0})) $m $((${mb:-0} + ${1:-0})) $((${mq:-0} + ${2:-0}))" > "$CNTF"
}
# today's and this month's numbers as JSON (zero when the stored day/month is old)
counts_json() {
	d=""; db=0; dq=0; m=""; mb=0; mq=0
	[ -f "$CNTF" ] && read -r d db dq m mb mq < "$CNTF"
	[ "$d" = "$(date +%Y%m%d)" ] || { db=0; dq=0; }
	[ "$m" = "$(date +%Y%m)" ] || { mb=0; mq=0; }
	yd=$(tail -n 1 "$DATA/counts_daily" 2> /dev/null)
	printf '{"day":%s,"dayq":%s,"month":%s,"monthq":%s,"yday":"%s"}' "${db:-0}" "${dq:-0}" "${mb:-0}" "${mq:-0}" "$yd"
}
# keep the query log from filling the USB drive: rotate above 20 MB (dnsmasq reopens its log on USR2)
log_size() { ls -l "$1" 2> /dev/null | awk '{ s = $5 } END { printf "%d", s + 0 }'; }
log_rotate() {
	sz=$(log_size "$LOGF"); [ "${sz:-0}" -gt 20971520 ] || return 1
	mv -f "$LOGF" "$LOGF.old"
	p=$(main_pid); [ -n "$p" ] && kill -USR2 "$p" 2> /dev/null
	log "rotated the query log ($((sz / 1048576)) MB)"
	return 0
}

# ---------- 2.8: stop devices from skipping the router's DNS ----------
FDNSF="$ADDON_DIR/forcedns"
FDPREV="$ADDON_DIR/forcedns.prev"
fd_get() { grep -m1 "^$1=" "$FDNSF" 2> /dev/null | cut -d= -f2; }
dnsf_on() { [ "$(nvram get dnsfilter_enable_x 2> /dev/null)" = 1 ] && [ "$(nvram get dnsfilter_mode 2> /dev/null)" = 11 ]; }
dnsf_active() { iptables -t nat -L PREROUTING -n 2> /dev/null | grep -q DNSFILTER; }
dnsf_set() { # 1 = router DNS for everyone, 0 = put back what was there before
	if [ "$1" = 1 ]; then
		dnsf_on && return 0
		[ -f "$FDPREV" ] || echo "$(nvram get dnsfilter_enable_x) $(nvram get dnsfilter_mode)" > "$FDPREV"
		nvram set dnsfilter_enable_x=1; nvram set dnsfilter_mode=11
	else
		[ -f "$FDPREV" ] || return 0
		pe=$(cut -d' ' -f1 "$FDPREV"); pm=$(cut -d' ' -f2 "$FDPREV"); rm -f "$FDPREV"
		nvram set dnsfilter_enable_x="${pe:-0}"; nvram set dnsfilter_mode="${pm:-0}"
	fi
	nvram commit
	service restart_dnsfilter > /dev/null 2>&1
	sleep 3
}
ipt_jump() { # table parent chain: chain exists, is empty, and the parent jumps to it first
	iptables -t "$1" -N "$3" 2> /dev/null
	iptables -t "$1" -F "$3"
	k=0; while [ "$k" -lt 20 ] && iptables -t "$1" -D "$2" -i br0 -j "$3" 2> /dev/null; do k=$((k + 1)); done
	iptables -t "$1" -I "$2" -i br0 -j "$3"
}
ipt_drop() { # table parent chain
	k=0; while [ "$k" -lt 20 ] && iptables -t "$1" -D "$2" -i br0 -j "$3" 2> /dev/null; do k=$((k + 1)); done
	iptables -t "$1" -F "$3" 2> /dev/null
	iptables -t "$1" -X "$3" 2> /dev/null
}
# firewall rules DivUI owns; re-applied by firewall-start and nat-start after every firewall restart
fw_apply() {
	if [ "$(fd_get dot)" = 1 ]; then
		ipt_jump filter FORWARD DIVUI_FWD
		iptables -A DIVUI_FWD -p tcp --dport 853 -j REJECT --reject-with tcp-reset
		iptables -A DIVUI_FWD -p udp --dport 853 -j REJECT
	else
		ipt_drop filter FORWARD DIVUI_FWD
	fi
	lip=$(lan_ip)
	if { [ -s "$DEVRF" ] || [ -s "$DPF" ]; } && [ -n "$lip" ]; then
		ipt_jump nat PREROUTING DIVUI_DNS
		# first match wins: paused device, then focus time, then the device's own profile
		if prof_running open; then
			for mac in $(dp_list | cut -d' ' -f1); do
				for pr in udp tcp; do iptables -t nat -A DIVUI_DNS -p "$pr" --dport 53 -m mac --mac-source "$mac" -j DNAT --to-destination "$lip:5301"; done
			done
		fi
		if prof_running focus; then
			for pid in $(focus_active_pids | cut -d' ' -f1); do
				for mac in $(grep "|$pid\$" "$DEVRF" 2> /dev/null | cut -d'|' -f1); do
					for pr in udp tcp; do iptables -t nat -A DIVUI_DNS -p "$pr" --dport 53 -m mac --mac-source "$mac" -j DNAT --to-destination "$lip:5302"; done
				done
			done
		fi
		cat "$DEVRF" 2> /dev/null | while IFS='|' read -r mac pf rest; do
			port=$(prof_port "$pf"); [ -n "$port" ] || continue
			prof_running "$pf" || continue
			for pr in udp tcp; do iptables -t nat -A DIVUI_DNS -p "$pr" --dport 53 -m mac --mac-source "$mac" -j DNAT --to-destination "$lip:$port"; done
		done
	else
		ipt_drop nat PREROUTING DIVUI_DNS
	fi
	bed_apply force
	return 0
}
do_fdns() { # "dns,dot"  (0/1 each)
	d=$(echo "$1" | cut -d, -f1 | tr -cd '01'); t=$(echo "$1" | cut -d, -f2 | tr -cd '01')
	od=$(fd_get dns)
	printf 'dns=%s\ndot=%s\n' "${d:-0}" "${t:-0}" > "$FDNSF"
	dnsf_set "${d:-0}"
	fw_apply
	# Firefox turns its own encrypted DNS off when this name does not resolve
	[ "${od:-0}" != "${d:-0}" ] && { restart_dns || return; }
	if [ "$d" = 1 ] && ! dnsf_active; then OK=false; MSG="Saved, but the router did not switch on its DNS redirect. Check LAN > DNSFilter in the router page."; return; fi
	MSG="Saved."
	[ "$d" = 1 ] && MSG="$MSG Every device now uses the router's DNS."
	[ "$t" = 1 ] && MSG="$MSG Encrypted DNS (DoT) is blocked."
	[ "$d" != 1 ] && [ "$t" != 1 ] && MSG="Saved. Devices may use their own DNS again."
}

# ---------- 2.8: per-device profiles ----------
# Strict devices: an extra small dnsmasq (port 5300) blocks chosen categories and forces Safe Search, then asks the main one (so Diversion still blocks ads).
# No-ad-blocking devices: an extra dnsmasq (port 5301) asks the internet DNS directly.
DEVRF="$ADDON_DIR/devrules"
PEOPLEF="$ADDON_DIR/people"
STRICTF="$ADDON_DIR/strict"
SCATS="Adult content|Dating|Gambling|VPN & proxy|Social media|Gaming|Video & streaming|Messaging & calls|Music & audio|Shopping|File sharing"
prof_port() { case "$1" in strict) echo 5300 ;; open) echo 5301 ;; focus) echo 5302 ;; esac; }
# per-instance query logs (lookups from Strict/Focus devices reach the main DNS as 127.0.0.1, so they log here with the real device)
prof_qlog() { echo "/tmp/divui-q-$1.log"; }
prof_pidf() { echo "/var/run/divui-prof-$1.pid"; }
prof_running() { p=$(cat "$(prof_pidf "$1")" 2> /dev/null); [ -n "$p" ] && kill -0 "$p" 2> /dev/null; }
prof_used() {
	case "$1" in
		focus) [ -n "$(focus_active_pids)" ] && return 0; return 1 ;;
		open) dp_list | grep -q . && return 0 ;;
	esac
	grep -q "^[^|]*|$1|" "$DEVRF" 2> /dev/null
}
# ---------- 4.0: pause blocking for one device (its lookups go to the no-ad-blocking DNS for a while) ----------
DPF="$ADDON_DIR/dpause"
dp_list() { # "MAC until" still running
	[ -s "$DPF" ] || return 0
	now=$(date +%s)
	while IFS='|' read -r m u; do case "$u" in '' | *[!0-9]*) continue ;; esac; [ "$u" -gt "$now" ] && echo "$m $u"; done < "$DPF"
}
dp_tick() { # drop finished pauses; 0 when something changed
	[ -s "$DPF" ] || return 1
	dp_list | tr ' ' '|' > "$DPF.tmp"
	if cmp -s "$DPF" "$DPF.tmp" 2> /dev/null; then rm -f "$DPF.tmp"; return 1; fi
	mv -f "$DPF.tmp" "$DPF"; [ -s "$DPF" ] || rm -f "$DPF"
	return 0
}
do_dpause() { # "MAC:minutes" (0 = resume)
	m=$(echo "${1%:*}" | tr 'abcdef' 'ABCDEF' | tr -cd '0-9A-F:'); mi=$(echo "${1##*:}" | tr -cd '0-9')
	echo "$m" | grep -qE '^([0-9A-F]{2}:){5}[0-9A-F]{2}$' || { OK=false; MSG="Unknown device."; return; }
	[ "${mi:-0}" -le 1440 ] || { OK=false; MSG="Up to 24 hours."; return; }
	{ dp_list | grep -v "^$m " | tr ' ' '|'; [ "${mi:-0}" -gt 0 ] && echo "$m|$(($(date +%s) + mi * 60))"; } > "$DPF.tmp"
	mv -f "$DPF.tmp" "$DPF"; [ -s "$DPF" ] || rm -f "$DPF"
	if prof_apply; then
		if [ "${mi:-0}" -gt 0 ]; then MSG="Blocking paused on this device for $(pause_label "$mi")."; else MSG="Blocking is back on for this device."; fi
	else OK=false; MSG="The no-ad-blocking DNS could not start, so the pause did not take effect."; fi
}
# ---------- 4.0: focus time (a person's devices use the Focus DNS at set times) ----------
do_focus() { # "1=0123456.1600.1900.1,2=...;c=4.5.6"  (c= Focus categories)
	cats=""; : > /tmp/divui.foc
	for kv in $(echo "$1" | tr ',' ' '); do
		k=${kv%%=*}; v=${kv#*=}
		[ "$k" = c ] && { cats=$(echo "$v" | tr -cd '0-9.'); continue; }
		pid=$(echo "$k" | tr -cd '0-9'); [ -n "$pid" ] || continue
		days=$(echo "$v" | cut -d. -f1 | tr -cd '0-6'); st=$(echo "$v" | cut -d. -f2 | tr -cd '0-9'); en=$(echo "$v" | cut -d. -f3 | tr -cd '0-9'); on=$(echo "$v" | cut -d. -f4 | tr -cd '01')
		echo "$st" | grep -qE '^([01][0-9]|2[0-3])[0-5][0-9]$' || continue
		echo "$en" | grep -qE '^([01][0-9]|2[0-3])[0-5][0-9]$' || continue
		[ "$st" = "$en" ] && continue
		echo "$pid|$days|$st|$en|${on:-0}" >> /tmp/divui.foc
	done
	sort -t'|' -k1,1n -u /tmp/divui.foc > "$FOCUSF"; rm -f /tmp/divui.foc
	[ -s "$FOCUSF" ] || rm -f "$FOCUSF"
	echo "cats=$cats" > "$FOCUSC"
	focus_apply force || { OK=false; MSG="Saved, but the Focus DNS could not start."; return; }
	n=$(grep -c '|1$' "$FOCUSF" 2> /dev/null); n=${n:-0}
	MSG="Saved. Focus time is set for $n person(s)."
	[ -n "$(focus_active_pids)" ] && MSG="$MSG It is focus time now for some of them."
	gen_devices
}
focus_apply() { # [force]  start/stop the Focus DNS and re-point devices when a focus window starts or ends
	fa=$(focus_active_pids | cut -d' ' -f1 | tr '\n' ' ' | sed 's/ *$//')
	[ "$1" != force ] && [ "$fa" = "$(cat /tmp/divui.focstate 2> /dev/null)" ] && return 0
	echo "$fa" > /tmp/divui.focstate
	[ -n "$fa" ] && [ "$1" = force ] && prof_running focus && { prof_stop focus; }
	log "focus time now on for people: ${fa:-nobody}"
	prof_apply
}
prof_stop() {
	p=$(cat "$(prof_pidf "$1")" 2> /dev/null)
	[ -n "$p" ] && kill "$p" 2> /dev/null
	rm -f "$(prof_pidf "$1")"
}
st_get() { grep -m1 "^$1=" "$STRICTF" 2> /dev/null | cut -d= -f2; }
strict_build() { rules_build strict; }
# rules for an extra DNS profile: strict = Strict categories (+ Safe Search if ticked);
# focus = Focus categories + Strict categories + Safe Search (focus time is at least as strict as Strict)
rules_build() {
	pf=${1:-strict}
	sel=$(st_get cats); [ -f "$STRICTF" ] || sel="0.1.2.3"
	ssf=$(st_get ss); [ -f "$STRICTF" ] || ssf=1
	if [ "$pf" = focus ]; then
		fc=$(grep -m1 '^cats=' "$FOCUSC" 2> /dev/null | cut -d= -f2); [ -f "$FOCUSC" ] || fc="4.5.6"
		sel="$sel.$fc"; ssf=1
	fi
	RF="$DATA/divui-prof-$pf.rules"
	SSFAIL=""
	{
		awk -F'|' -v sel="$sel" -v cats="$SCATS" 'BEGIN { n = split(cats, C, "|"); m = split(sel, S, "."); for (i = 1; i <= m; i++) if (S[i] != "") want[C[S[i] + 1]] = 1 }
		($2 in want) && $4 !~ /^list:/ { k = split($6, a, ","); for (i = 1; i <= k; i++) if (a[i] != "") print "server=/" a[i] "/" }' "$SVC_FILE"
		[ -s "$DATA/src/hz_doh.txt" ] && awk 'NF { print "server=/" $0 "/" }' "$DATA/src/hz_doh.txt"
		echo "server=/use-application-dns.net/"
		if [ "$ssf" = 1 ]; then
			names=""; for x in $GDOMS; do names="$names $x www.$x"; done
			ss_line forcesafesearch.google.com "$names"
			ss_line restrict.youtube.com "www.youtube.com m.youtube.com youtubei.googleapis.com youtube.googleapis.com www.youtube-nocookie.com"
			ss_line strict.bing.com "www.bing.com bing.com"
			ss_line safe.duckduckgo.com "duckduckgo.com www.duckduckgo.com start.duckduckgo.com html.duckduckgo.com"
		fi
	} > "$RF.tmp"
	# keep the previous Safe Search addresses if a lookup failed
	if [ -n "$SSFAIL" ] && [ -s "$RF" ]; then
		grep '^host-record=' "$RF" >> "$RF.tmp"
	fi
	sort -u "$RF.tmp" > "$RF"
	rm -f "$RF.tmp"
}
prof_conf() { # profile
	lip=$(lan_ip)
	{
		echo "port=$(prof_port "$1")"
		echo "listen-address=$lip"
		echo "bind-interfaces"
		echo "no-resolv"
		echo "no-hosts"
		echo "cache-size=1000"
		echo "pid-file=$(prof_pidf "$1")"
		if [ "$(log_want_state)" != off ]; then echo "log-queries"; echo "log-async"; echo "log-facility=$(prof_qlog "$1")"; fi
		if [ "$1" = strict ] || [ "$1" = focus ]; then
			echo "server=127.0.0.1"
			echo "conf-file=$DATA/divui-prof-$1.rules"
		else
			echo "server=//127.0.0.1"
			dm=$(nvram get lan_domain 2> /dev/null); [ -n "$dm" ] && echo "server=/$dm/127.0.0.1"
			echo "server=/router.asus.com/127.0.0.1"
			if grep -q '^server=' /tmp/resolv.dnsmasq 2> /dev/null; then echo "servers-file=/tmp/resolv.dnsmasq"
			else echo "server=1.1.1.1"; echo "server=1.0.0.1"; fi
		fi
	} > "$DATA/divui-prof-$1.conf"
}
prof_start() { # profile
	prof_stop "$1"
	mkdir -p "$DATA"
	case "$1" in strict | focus) rules_build "$1" ;; esac
	prof_conf "$1"
	b=/usr/sbin/dnsmasq; [ -x "$b" ] || b=dnsmasq
	"$b" --conf-file="$DATA/divui-prof-$1.conf" > /tmp/divui.perr 2>&1
	i=0
	while [ "$i" -lt 5 ]; do
		sleep 1; i=$((i + 1))
		prof_running "$1" && return 0
	done
	log "profile $1 did not start: $(head -n 1 /tmp/divui.perr)"
	return 1
}
prof_apply() { # [keep]  keep = only restart instances that died
	PFAIL=""; ch=""
	for pf in strict open focus; do
		if prof_used "$pf"; then
			[ "$1" = keep ] && prof_running "$pf" && continue
			ch=1
			prof_start "$pf" || { PFAIL="$PFAIL $pf"; prof_stop "$pf"; }
		elif prof_running "$pf" || [ -f "$(prof_pidf "$pf")" ]; then
			ch=1; prof_stop "$pf"
		fi
	done
	{ [ "$1" != keep ] || [ -n "$ch" ]; } && fw_apply
	[ -z "$PFAIL" ]
}
pf_name() { case "$1" in strict) echo "Strict" ;; open) echo "No ad blocking" ;; esac; }
# "c=0.1.2,ss=1,p3=<name>:strict,AA:BB:CC:DD:EE:FF=strict:3,..."
# p<id>=<url-encoded name>:<rule> defines a person; a device's value is its rule plus the person it belongs to (if any)
do_devp() {
	: > /tmp/divui.devr; : > /tmp/divui.ppl; sel=""; ssf=0
	for kv in $(echo "$1" | tr ',' ' '); do
		k=${kv%%=*}; v=${kv#*=}
		case "$k" in
			c) sel=$(echo "$v" | tr -cd '0-9.') ;;
			ss) ssf=$(echo "$v" | tr -cd '01') ;;
			p[0-9]*)
				pid=$(echo "${k#p}" | tr -cd '0-9'); [ -n "$pid" ] || continue
				pn=$(echo "${v%:*}" | tr -cd 'A-Za-z0-9%._~-' | cut -c1-120); pr=${v##*:}
				case "$pr" in strict | open | normal) ;; *) pr=normal ;; esac
				[ -n "$pn" ] && echo "$pid|$pn|$pr" >> /tmp/divui.ppl
				;;
			*)
				m=$(echo "$k" | tr 'abcdef' 'ABCDEF' | tr -cd '0-9A-F:')
				echo "$m" | grep -qE '^([0-9A-F]{2}:){5}[0-9A-F]{2}$' || continue
				r=${v%%:*}; pid=""; case "$v" in *:*) pid=$(echo "${v#*:}" | tr -cd '0-9') ;; esac
				case "$r" in strict | open) ;; *) r=normal ;; esac
				[ "$r" = normal ] && [ -z "$pid" ] && continue
				echo "$m|$r|$pid" >> /tmp/divui.devr
				;;
		esac
	done
	printf 'cats=%s\nss=%s\n' "$sel" "${ssf:-0}" > "$STRICTF"
	sort -u /tmp/divui.devr > "$DEVRF"; rm -f /tmp/divui.devr
	[ -s "$DEVRF" ] || rm -f "$DEVRF"
	sort -t'|' -k1,1n -u /tmp/divui.ppl > "$PEOPLEF"; rm -f /tmp/divui.ppl
	[ -s "$PEOPLEF" ] || rm -f "$PEOPLEF"
	nd=$(grep -cE '\|(strict|open)\|' "$DEVRF" 2> /dev/null); nd=${nd:-0}
	if prof_apply; then
		if [ "$nd" = 0 ]; then MSG="Saved. All devices use normal blocking."; else MSG="Saved. $nd device(s) have their own rules."; fi
	else
		PFAIL=${PFAIL# }
		OK=false; MSG="Saved, but the $PFAIL profile could not start, so those devices keep normal blocking."
		alert warn "A device profile could not start ($PFAIL). Those devices use normal blocking."
	fi
	[ -n "$SSFAIL" ] && MSG="$MSG Safe Search addresses could not be looked up:$SSFAIL."
	bed_apply force
	gen_devices
}

# ---------- 2.8: swap file ----------
SWJOB=/tmp/divui.swapjob
usb_root() { r=$(readlink -f /opt 2> /dev/null); case "$r" in /tmp/mnt/*/*) echo "$r" | cut -d/ -f1-4 ;; esac; }
swap_mb() { awk 'NR > 1 { s += $3 } END { printf "%d", s / 1024 }' /proc/swaps 2> /dev/null; }
swap_running() { [ -f "$SWJOB" ] && kill -0 "$(cat "$SWJOB" 2> /dev/null)" 2> /dev/null; }
swap_job() {
	echo $$ > "$SWJOB"
	r=$(usb_root); f="$r/myswap.swp"
	if [ -z "$r" ]; then alert bad "Swap: the USB drive was not found."; rm -f "$SWJOB"; return; fi
	if [ ! -f "$f" ]; then
		fr=$(df -k "$r" 2> /dev/null | tail -n 1 | awk '{ print $(NF - 2) }')
		if [ "${fr:-0}" -lt 1500000 ]; then alert warn "Swap: the USB drive needs at least 1.5 GB free."; rm -f "$SWJOB"; return; fi
		log "creating swap file $f"
		if ! dd if=/dev/zero of="$f" bs=1048576 count=1024 > /dev/null 2>&1 || ! mkswap "$f" > /dev/null 2>&1; then
			rm -f "$f"; alert bad "Swap: could not create the swap file."; rm -f "$SWJOB"; return
		fi
		chmod 600 "$f"
	fi
	swapon "$f" > /dev/null 2>&1
	grep -q "swapon $f" /jffs/scripts/post-mount 2> /dev/null || add_hook /jffs/scripts/post-mount "[ -f $f ] && swapon $f"
	if [ "$(swap_mb)" -gt 0 ]; then log "swap on: $(swap_mb) MB"; else alert bad "Swap: the file was made but could not be switched on."; fi
	rm -f "$SWJOB"
	lock; detect; gen_status; unlock
}

# ---------- 2.9: Diversion version check and update (uses amtm's update command in Diversion) ----------
DVUPF=/tmp/divui.dvup
DVCHK="$DATA/divcheck"
div_bin() { [ -x /opt/bin/diversion ] && echo /opt/bin/diversion; }
dv_clean() { tr -d '\033\r' | sed -e 's/\[[0-9;]*[mK]//g' -e 's/[[:space:]]*$//' | grep -v '^[[:space:]]*$'; }
dvlog() { echo "$(date '+%H:%M:%S') $*" >> "$WEB/divup.htm"; }
dv_running() { [ -f "$DVUPF" ] && kill -0 "$(cat "$DVUPF" 2> /dev/null)" 2> /dev/null; }
DV_REMOTE="https://diversion.ch/diversion_adblocking/diversion"
# 1 when version $1 is newer than $2
ver_gt() { awk -v a="$1" -v b="$2" 'BEGIN { n = split(a, x, "."); m = split(b, y, "."); k = n; if (m > k) k = m; for (i = 1; i <= k; i++) { p = x[i] + 0; q = y[i] + 0; if (p > q) { print 1; exit } if (p < q) { print 0; exit } } print 0 }'; }
div_check() { # writes $DVCHK: yes|no|err  date  installed  note   (compares with the version Diversion publishes)
	now=$(date '+%Y-%m-%d %H:%M'); cur=$(div_version)
	if [ -z "$(div_bin)" ]; then echo "err|$now|$cur|Diversion's script was not found." > "$DVCHK"; return 2; fi
	# every curl on the router, then again without checking the certificate (old routers have old certificate lists)
	# plain curl, like amtm does (diversion.ch answers other client names with a web page)
	find_curl; got=""; FERR="curl is not installed"
	for k in "" k; do
		for c in $CURLS; do
			rm -f /tmp/divui.dvrem
			if "$c" -fsSL$k --retry 1 --connect-timeout 15 --max-time 60 -o /tmp/divui.dvrem "$DV_REMOTE" 2> /tmp/divui.cerr && head -n 3 /tmp/divui.dvrem | grep -q '^#'; then got=1; break 2; fi
			[ -s /tmp/divui.dvrem ] && FERR="got a web page instead of the script" || FERR="${c##*/}: $(head -n 1 /tmp/divui.cerr | cut -c1-100)"
		done
	done
	if [ -z "$got" ] && [ ! -s /tmp/divui.dvrem ]; then
		echo "err|$now|$cur|Could not download from diversion.ch ($FERR). Try again later." > "$DVCHK"; rm -f /tmp/divui.dvrem; return 2
	fi
	rv=""; same=1
	# Diversion's script: a shell script that sets VERSION= (the first lines may change between releases)
	if head -n 3 /tmp/divui.dvrem | grep -q '^#' && grep -qi 'diversion' /tmp/divui.dvrem; then
		rv=$(grep -m1 -E '^[[:space:]]*(readonly[[:space:]]+)?VERSION=' /tmp/divui.dvrem | cut -d= -f2 | tr -cd '0-9.')
		[ "$(md5sum < /tmp/divui.dvrem)" = "$(md5sum < "$(div_bin)")" ] || same=""
	fi
	if [ -z "$rv" ]; then
		got=$(head -c 40 /tmp/divui.dvrem | tr -cd 'A-Za-z0-9 #!/._<>-'); rm -f /tmp/divui.dvrem
		echo "err|$now|$cur|diversion.ch sent something unexpected (starts with: ${got:-nothing}). Try again later." > "$DVCHK"; return 2
	fi
	rm -f /tmp/divui.dvrem
	if [ "$(ver_gt "$rv" "$cur")" = 1 ]; then echo "yes|$now|$cur|Latest version: $rv" > "$DVCHK"; return 0; fi
	# same number but a changed file: Diversion calls this a minor update
	if [ "$rv" = "$cur" ] && [ -z "$same" ]; then echo "yes|$now|$cur|Minor update: same version number ($rv), updated file" > "$DVCHK"; return 0; fi
	echo "no|$now|$cur|Latest version: $rv" > "$DVCHK"; return 1
}
do_divcheck() {
	mkdir -p "$DATA"
	div_check; rc=$?
	cur=$(div_version)
	case "$rc" in
		0) MSG="Update available: $(cut -d'|' -f4 "$DVCHK") (you have $cur)." ;;
		1) MSG="Diversion $cur is the latest version." ;;
		*) OK=false; MSG=$(cut -d'|' -f4 "$DVCHK") ;;
	esac
}
dv_job() {
	echo $$ > "$DVUPF"
	: > "$WEB/divup.htm"
	b=$(div_bin); old=$(div_version)
	dvlog "Saving a DivUI backup to the USB drive first"
	lock; detect; usb_backup manual > /dev/null 2>&1; unlock
	dvlog "Updating Diversion $old (DNS restarts during the update)"
	"$b" amtmupdate < /dev/null > /tmp/divui.dvout 2>&1 &
	bp=$!; i=0
	while kill -0 "$bp" 2> /dev/null && [ "$i" -lt 600 ]; do
		sleep 3; i=$((i + 3))
		dv_clean < /tmp/divui.dvout | tail -n 25 > "$WEB/divup.out.htm"
	done
	if kill -0 "$bp" 2> /dev/null; then kill "$bp" 2> /dev/null; dvlog "Stopped: the update took longer than 10 minutes."; fi
	dv_clean < /tmp/divui.dvout | tail -n 25 > "$WEB/divup.out.htm"; rm -f /tmp/divui.dvout
	# Diversion rewrites some router scripts while updating: put DivUI's hooks back and make sure its rules are loaded
	dvlog "Checking DivUI is still connected"
	hk=""; grep -q 'divui.sh postconf' /jffs/scripts/dnsmasq.postconf 2> /dev/null || hk=1
	add_hook /jffs/scripts/services-start "$ADDON_DIR/divui.sh mount &"
	add_hook /jffs/scripts/service-event "$ADDON_DIR/divui.sh service_event \"\$@\" &"
	add_hook /jffs/scripts/dnsmasq.postconf "$ADDON_DIR/divui.sh postconf \"\$1\""
	sh "$0" mount > /dev/null 2>&1
	lock; detect
	if [ -n "$hk" ] || ! grep -q 'divui' "$DNSCONF" 2> /dev/null; then dvlog "Reloading DNS with DivUI's rules"; restart_dns; fi
	new=$(div_version)
	if [ "$new" != "$old" ]; then dvlog "Done: Diversion $old is now $new"
	else dvlog "Done: Diversion is still $old (no newer version was installed)"; fi
	div_check > /dev/null 2>&1
	rm -f "$DVUPF"
	gen_status; unlock
}

# ---------- 3.0: bedtime (internet off for a person's devices at set times) ----------
BEDF="$ADDON_DIR/bedtime"     # pid|days(0-6, Sunday=0, the day bedtime starts)|start HHMM|end HHMM|on
bed_x() { x=$(cat "/tmp/divui.bedx.$1" 2> /dev/null); case "$x" in '' | *[!0-9]*) echo 0 ;; *) echo "$x" ;; esac; }
koff_hm() { # epoch -> HHMM (local clock)
	h=$(date +%H | sed 's/^0//'); mi=$(date +%M | sed 's/^0//'); n=$(date +%s)
	t=$(( (${h:-0} * 60 + ${mi:-0} + ($1 - n + 59) / 60) % 1440 ))
	printf '%02d%02d\n' $((t / 60)) $((t % 60))
}
bed_active_pids() { { win_active_pids "$BEDF" bed; koff_list | while read -r p u; do echo "$p $(koff_hm "$u")"; done; } | awk '!s[$1]++'; }
KOFF="$ADDON_DIR/kidoff"      # pid|until  (internet off now for a person, from the Dashboard)
koff_list() { # "pid until" still running
	[ -s "$KOFF" ] || return 0
	now=$(date +%s)
	while IFS='|' read -r p u; do case "$u" in '' | *[!0-9]*) continue ;; esac; [ "$u" -gt "$now" ] && echo "$p $u"; done < "$KOFF"
}
do_koff() { # "pid:minutes"  0 = internet back on, "morning" = until 7:00 AM
	pid=$(echo "${1%%:*}" | tr -cd '0-9'); m=$(echo "${1#*:}" | tr -cd '0-9a-z')
	[ -n "$pid" ] && grep -q "^$pid|" "$PEOPLEF" 2> /dev/null || { OK=false; MSG="Unknown person."; return; }
	nm=$(grep -m1 "^$pid|" "$PEOPLEF" | cut -d'|' -f2 | sed 's/%20/ /g')
	plab=""; [ "$m" = morning ] && { m=$(mins_to_morning); plab="until 7:00 AM"; }
	case "$m" in '' | *[!0-9]*) OK=false; MSG="Unknown length."; return ;; esac
	[ "$m" -le 1440 ] || { OK=false; MSG="Up to 24 hours."; return; }
	{ koff_list | grep -v "^$pid " | tr ' ' '|'; [ "$m" -gt 0 ] && echo "$pid|$(($(date +%s) + m * 60))"; } > "$KOFF.tmp"
	mv -f "$KOFF.tmp" "$KOFF"; [ -s "$KOFF" ] || rm -f "$KOFF"
	if [ "$m" -gt 0 ]; then
		rm -f "/tmp/divui.bedx.$pid"
		[ -n "$plab" ] || plab="for $(pause_label "$m")"
		MSG="Internet is off for $nm $plab."
		( sleep $((m * 60 + 5)); "$ADDON_DIR/divui.sh" tick ) > /dev/null 2>&1 &
	else MSG="Internet is back on for $nm."; fi
	bed_apply force
	if ! grep -q "|$pid\$" "$DEVRF" 2> /dev/null; then MSG="$MSG $nm has no devices yet, so nothing changes. Set their devices in Devices & people."; fi
}
FOCUSF="$ADDON_DIR/focus"     # same format as bedtime
FOCUSC="$ADDON_DIR/focuscats"
focus_active_pids() { win_active_pids "$FOCUSF" focus; }
win_active_pids() { # file kind -> "pid end" for every person whose window is on now
	BEDF_W="$1"; [ -s "$BEDF_W" ] || return 0
	hm="1$(date +%H%M)"; wd=$(date +%w); yd=$(((wd + 6) % 7)); now=$(date +%s)
	while IFS='|' read -r pid days st en on; do
		[ "$on" = 1 ] || continue
		[ "$2" = bed ] && [ "$(bed_x "$pid")" -gt "$now" ] && continue
		s1="1$st"; e1="1$en"; act=""
		if [ "$s1" -lt "$e1" ]; then
			case "$days" in *"$wd"*) [ "$hm" -ge "$s1" ] && [ "$hm" -lt "$e1" ] && act=1 ;; esac
		else
			case "$days" in *"$wd"*) [ "$hm" -ge "$s1" ] && act=1 ;; esac
			case "$days" in *"$yd"*) [ "$hm" -lt "$e1" ] && act=1 ;; esac
		fi
		[ -n "$act" ] && echo "$pid $en"
	done < "$BEDF_W"
}
bed_rules() { # ipt-command  -> rebuild DIVUI_BED for the active people
	"$1" -N DIVUI_BED 2> /dev/null; "$1" -F DIVUI_BED
	k=0; while [ "$k" -lt 20 ] && "$1" -D FORWARD -i br0 -j DIVUI_BED 2> /dev/null; do k=$((k + 1)); done
	[ -n "$act" ] || { "$1" -X DIVUI_BED 2> /dev/null; return 0; }
	"$1" -I FORWARD -i br0 -j DIVUI_BED
	for pid in $act; do
		for mac in $(grep "|$pid\$" "$DEVRF" 2> /dev/null | cut -d'|' -f1); do
			"$1" -A DIVUI_BED -m mac --mac-source "$mac" -p tcp -j REJECT --reject-with tcp-reset
			"$1" -A DIVUI_BED -m mac --mac-source "$mac" -j REJECT
		done
	done
}
bed_apply() { # [force]  only touches the firewall when someone's bedtime starts or ends
	act=$(bed_active_pids | cut -d' ' -f1 | tr '\n' ' ' | sed 's/ *$//')
	[ "$1" != force ] && [ "$act" = "$(cat /tmp/divui.bedstate 2> /dev/null)" ] && return 0
	old=$(cat /tmp/divui.bedstate 2> /dev/null)
	echo "$act" > /tmp/divui.bedstate
	bed_rules iptables
	ip6tables -L FORWARD -n > /dev/null 2>&1 && bed_rules ip6tables
	if [ "$act" != "$old" ]; then
		log "bedtime now on for people: ${act:-nobody}"
		now=$(date +%s); mkdir -p "$DATA"; touch "$DATA/bedopen"
		for p in $act; do grep -q "^$p " "$DATA/bedopen" || echo "$p $now" >> "$DATA/bedopen"; done
		while read -r p st; do
			case " $act " in *" $p "*) echo "$p $st" ;; *) echo "$p $st $now" >> "$DATA/bedlog" ;; esac
		done < "$DATA/bedopen" > "$DATA/bedopen.tmp"
		mv -f "$DATA/bedopen.tmp" "$DATA/bedopen"
		[ -f "$DATA/bedlog" ] && { tail -n 300 "$DATA/bedlog" > "$DATA/bedlog.tmp"; mv -f "$DATA/bedlog.tmp" "$DATA/bedlog"; }
	fi
	return 0
}
bed_now_json() { bed_active_pids | tr ' ' '@' | tr '\n' ' ' | sed 's/ *$//'; }
bed_x_json() { for f in /tmp/divui.bedx.*; do [ -f "$f" ] || continue; x=$(cat "$f"); [ "$x" -gt "$(date +%s)" ] 2> /dev/null && printf '%s@%s ' "${f##*.}" "$x"; done | sed 's/ *$//'; }
do_bed() { # "1=0123456.2100.0630.1,2=..."
	: > /tmp/divui.bed
	for kv in $(echo "$1" | tr ',' ' '); do
		pid=$(echo "${kv%%=*}" | tr -cd '0-9'); v=${kv#*=}
		days=$(echo "$v" | cut -d. -f1 | tr -cd '0-6'); st=$(echo "$v" | cut -d. -f2 | tr -cd '0-9'); en=$(echo "$v" | cut -d. -f3 | tr -cd '0-9'); on=$(echo "$v" | cut -d. -f4 | tr -cd '01')
		[ -n "$pid" ] || continue
		echo "$st" | grep -qE '^([01][0-9]|2[0-3])[0-5][0-9]$' || continue
		echo "$en" | grep -qE '^([01][0-9]|2[0-3])[0-5][0-9]$' || continue
		[ "$st" = "$en" ] && continue
		echo "$pid|$days|$st|$en|${on:-0}" >> /tmp/divui.bed
	done
	sort -t'|' -k1,1n -u /tmp/divui.bed > "$BEDF"; rm -f /tmp/divui.bed
	[ -s "$BEDF" ] || rm -f "$BEDF"
	bed_apply force
	n=$(grep -c '|1$' "$BEDF" 2> /dev/null); n=${n:-0}
	MSG="Saved. Bedtime is set for $n person(s)."
	[ -n "$act" ] && MSG="$MSG It is bedtime now for some of them, so their internet is off."
	gen_devices
}
do_bedx() { # "pid:minutes"  (0 = cancel extra time)
	pid=$(echo "${1%%:*}" | tr -cd '0-9'); m=$(echo "${1#*:}" | tr -cd '0-9')
	[ -n "$pid" ] || { OK=false; MSG="Unknown person."; return; }
	if [ "${m:-0}" != 0 ] && koff_list | grep -q "^$pid "; then { koff_list | grep -v "^$pid " | tr ' ' '|'; } > "$KOFF.tmp"; mv -f "$KOFF.tmp" "$KOFF"; [ -s "$KOFF" ] || rm -f "$KOFF"; fi
	if [ "${m:-0}" = 0 ]; then rm -f "/tmp/divui.bedx.$pid"; MSG="Extra time cancelled."
	else
		echo $(($(date +%s) + m * 60)) > "/tmp/divui.bedx.$pid"
		mkdir -p "$DATA"; echo "$(date +%s) $pid $m" >> "$DATA/bedxlog"
		tail -n 200 "$DATA/bedxlog" > "$DATA/bedxlog.tmp" && mv -f "$DATA/bedxlog.tmp" "$DATA/bedxlog"
		MSG="Internet is back for $m more minutes."
	fi
	bed_apply force
}

# ---------- 3.3: Diversion controls (the same way Diversion's own page does it) ----------
DVCONF() { echo "$DIV_DIR/.conf/diversion.conf"; }
dv_get() { grep -m1 "^$1=" "$(DVCONF)" 2> /dev/null | cut -d= -f2- | sed -e 's/^"//' -e 's/"$//'; }
DVPROC=/opt/share/diversion/webui/process.div
# blocking-file sizes Diversion itself knows (case labels in its write_bf), plus the current one
dv_bftypes() {
	{
		sed -n '/write_bf *()/,/^}/p' "$DIV_DIR/file/functions.div" 2> /dev/null | grep -oE '^[[:space:]]*"?[A-Z][A-Za-z-]*"?[[:space:]]*\)' | tr -d '") \t'
		dv_get bfType
	} | grep -v '^$' | awk '!s[$0]++' | tr '\n' ',' | sed 's/,$//'
}
dv_json() {
	al=$(grep -c '^[^#]' "$DIV_DIR/list/allowlist" 2> /dev/null); dn=$(grep -c '^[^#]' "$DIV_DIR/list/denylist" 2> /dev/null)
	printf '{"st":"%s","ab":"%s","lg":"%s","bf":"%s","bfopts":"%s","bfd":"%s","bld":"%s","ads":"%s","adsw":"%s","adsn":"%s","since":"%s","last":"%s","bfday":"%s","bfhour":"%s","bflast":"%s","bferr":"%s","comm":"%s","al":%s,"dn":%s,"blupd":"%s","web":%s}' \
		"$(dv_get DIVERSION_STATUS)" "$(dv_get adblocking)" "$(dv_get logging)" "$(dv_get bfType)" "$(dv_bftypes)" \
		"$(dv_get bfDomains)" "$(dv_get blockedDomains)" "$(dv_get adsBlocked)" "$(dv_get adsWeek)" "$(dv_get adsNew)" \
		"$(json_str "$(dv_get adsPrevCount)")" "$(json_str "$(dv_get adsLastCount)")" "$(dv_get bfUpdateDay)" "$(dv_get bfUpdateHour)" \
		"$(json_str "$(dv_get bfUpdateLastRun)")" "$(json_str "$(dv_get blUpdateErr)")" "$(dv_get commDay)" "${al:-0}" "${dn:-0}" \
		"$(json_str "$(am_settings_get Diversion_blUpd 2> /dev/null)")" "$([ -x "$DVPROC" ] && echo true || echo false)"
}
# hand an action to Diversion's own page handler
dv_web() { # action sub_action key value
	am_settings_set Diversion_action "$1"
	[ -n "$2" ] && am_settings_set Diversion_sub_action "$2"
	[ -n "$3" ] && am_settings_set "$3" "$4"
	"$DVPROC" start > /dev/null 2>&1 &
}
do_dvact() { # "what:value"
	b=$(div_bin); w=${1%%:*}; v=${1#*:}
	[ -n "$b" ] || { OK=false; MSG="Diversion's script was not found."; return; }
	case "$w" in
		blupdate | countads | restart) ;;
		*) [ -x "$DVPROC" ] || { OK=false; MSG="Diversion's web page is not installed, so this setting has to be changed in amtm."; return; } ;;
	esac
	case "$w" in
		state)
			case "$v" in enabled | disabled) ;; *) OK=false; MSG="Unknown state."; return ;; esac
			dv_web state "" Diversion_state "$v"; MSG="Diversion is being turned $([ "$v" = enabled ] && echo on || echo off). DNS restarts." ;;
		adblocking | logging)
			case "$v" in on | off) ;; *) OK=false; MSG="Unknown value."; return ;; esac
			dv_web "$w" "" "Diversion_$w" "$v"; MSG="Diversion $w turned $v. DNS restarts." ;;
		bftype)
			echo ",$(dv_bftypes)," | grep -q ",$v," || { OK=false; MSG="Diversion does not offer that list size."; return; }
			[ "$v" = Custom ] && { OK=false; MSG="Custom lists are set up on Diversion's own page."; return; }
			dv_web blockinglist bfType Diversion_bfType "$v"; MSG="Switching Diversion to the $v list and downloading it. This takes a few minutes." ;;
		bfday)
			case "$v" in Monday | Tuesday | Wednesday | Thursday | Friday | Saturday | Sunday | Daily | "Monday, Thursday" | "Tuesday, Friday" | "Wednesday, Saturday" | "Thursday, Sunday" | "Friday, Monday" | "Saturday, Tuesday" | "Sunday, Wednesday") ;;
				*) OK=false; MSG="Unknown update day."; return ;; esac
			dv_web options UpdateDay Diversion_bfUpdateDay "$v"; MSG="Diversion's list now updates on: $v." ;;
		bfhour)
			v=$(echo "$v" | tr -cd '0-9'); [ -n "$v" ] && [ "$v" -le 23 ] || { OK=false; MSG="Choose an hour from 0 to 23."; return; }
			dv_web options UpdateHour Diversion_bfUpdateHour "$v"; MSG="Diversion's list now updates at $v:10." ;;
		blupdate) "$b" sh-bl-update > /dev/null 2>&1 & MSG="Diversion is updating its blocking list. This takes a few minutes." ;;
		countads) "$b" ac > /dev/null 2>&1 & MSG="Diversion is counting blocked ads. The numbers refresh in a moment." ;;
		restart) "$b" sh-restart > /dev/null 2>&1 & MSG="Restarting Diversion. DNS restarts." ;;
		*) OK=false; MSG="Unknown Diversion action." ;;
	esac
}

# ---------- 4.0: weekly report and top sites per device ----------
# report.htm lines:  W|from|to|made   P|pid|blocked|lookups|bedtime minutes|extra minutes   T|pid|domain|blocked   (pid "-" = devices with no person)
gen_report() {
	mkdir -p "$WEB" "$STATD"
	now=$(date +%s); since=$((now - 7 * 86400))
	files_d=$(ls -1 "$STATD"/d-* 2> /dev/null | sort -r | head -n 7); files_t=$(ls -1 "$STATD"/t-* 2> /dev/null | sort -r | head -n 7)
	cat "$DEVRF" 2> /dev/null | awk -F'|' '$3 != "" { print $1, $3 }' > /tmp/divui.mp
	{
		echo "W|$(date -d "@$since" '+%b %d' 2> /dev/null || echo '7 days ago')|$(date '+%b %d')|$(date '+%Y-%m-%d %H:%M')"
		# lookups and blocks per person
		[ -n "$files_d" ] && cat $files_d | awk 'FILENAME == "/tmp/divui.mp" { p[$1] = $2; next } { k = ($1 in p) ? p[$1] : "-"; q[k] += $2; b[k] += $3 } END { for (k in q) print k, q[k], b[k] }' /tmp/divui.mp - > /tmp/divui.rq
		# bedtime minutes in the last 7 days (finished nights plus one still running)
		{ cat "$DATA/bedlog" 2> /dev/null; awk -v n="$now" '{ print $1, $2, n }' "$DATA/bedopen" 2> /dev/null; } | awk -v s="$since" '{ a = $2; if (a < s) a = s; if ($3 > a) m[$1] += int(($3 - a) / 60) } END { for (k in m) print k, m[k] }' > /tmp/divui.rb
		awk -v s="$since" '$1 >= s { x[$2] += $3 } END { for (k in x) print k, x[k] }' "$DATA/bedxlog" 2> /dev/null > /tmp/divui.rx
		cut -d'|' -f1 "$PEOPLEF" 2> /dev/null > /tmp/divui.rp; echo "-" >> /tmp/divui.rp
		while read -r pid; do
			qq=$(awk -v p="$pid" '$1 == p { print $2 }' /tmp/divui.rq 2> /dev/null); bb=$(awk -v p="$pid" '$1 == p { print $3 }' /tmp/divui.rq 2> /dev/null)
			bm=$(awk -v p="$pid" '$1 == p { print $2 }' /tmp/divui.rb); xm=$(awk -v p="$pid" '$1 == p { print $2 }' /tmp/divui.rx)
			echo "P|$pid|${bb:-0}|${qq:-0}|${bm:-0}|${xm:-0}"
		done < /tmp/divui.rp
		# top blocked sites per person
		[ -n "$files_t" ] && cat $files_t | awk -F'|' 'FILENAME == "/tmp/divui.mp" { split($0, z, " "); p[z[1]] = z[2]; next } $4 > 0 { k = (($1 in p) ? p[$1] : "-") "|" $2; b[k] += $4 } END { for (k in b) print k "|" b[k] }' /tmp/divui.mp - | sort -t'|' -k1,1 -k3,3nr | awk -F'|' '{ n[$1]++; if (n[$1] <= 8) print "T|" $0 }'
	} > "$WEB/report.htm.tmp$$"
	mv -f "$WEB/report.htm.tmp$$" "$WEB/report.htm"
	rm -f /tmp/divui.mp /tmp/divui.rq /tmp/divui.rb /tmp/divui.rx /tmp/divui.rp
}
# devstats.htm for one device:  Q|domain|lookups   B|domain|blocked|service id|service name
gen_devstats() { # MAC days
	m=$(echo "$1" | tr 'abcdef' 'ABCDEF' | tr -cd '0-9A-F:.'); dd=$(echo "$2" | tr -cd '0-9'); [ -n "$dd" ] || dd=1
	files=$(ls -1 "$STATD"/t-* 2> /dev/null | sort -r | head -n "$dd")
	: > /tmp/divui.ds
	[ -n "$files" ] && cat $files | awk -F'|' -v m="$m" '$1 == m { q[$2] += $3; b[$2] += $4 } END { for (d in q) print d "|" q[d] "|" b[d] }' > /tmp/divui.ds
	# service catalogue: domain -> id|name, matched on the domain or any parent
	awk -F'|' '$4 !~ /^list:/ { n = split($6, a, ","); for (i = 1; i <= n; i++) if (a[i] != "") print a[i] "|" $1 "|" $3 }' "$SVC_FILE" > /tmp/divui.sm 2> /dev/null
	{
		sort -t'|' -k2,2nr /tmp/divui.ds | head -n 30 | awk -F'|' '{ print "Q|" $1 "|" $2 }'
		awk -F'|' '$3 > 0' /tmp/divui.ds | sort -t'|' -k3,3nr | head -n 30 | awk -F'|' 'FILENAME == "/tmp/divui.sm" { s[$1] = $2 "|" $3; next } {
			d = $1; sv = ""
			while (d != "") { if (d in s) { sv = s[d]; break } i = index(d, "."); if (i == 0) break; d = substr(d, i + 1) }
			if (sv == "") sv = "|"
			print "B|" $1 "|" $3 "|" sv }' /tmp/divui.sm -
	} > "$WEB/devstats.htm"
	rm -f /tmp/divui.ds /tmp/divui.sm
	MSG="Top sites for this device (last $dd day$([ "$dd" = 1 ] || echo s))."
}
# switch one catalogue service on (Block TikTok from the top-sites list)
do_svc_on() {
	id=$(echo "$1" | tr -cd 'a-z0-9_')
	awk -F'|' -v i="$id" '$1 == i && $4 !~ /^list:/ { f = 1 } END { exit !f }' "$SVC_FILE" || { OK=false; MSG="Unknown service."; return; }
	touch "$SVC_ON"; grep -Fxq "$id" "$SVC_ON" && { MSG="That service is already blocked."; return; }
	echo "$id" >> "$SVC_ON"; svc_build
	restart_dns && MSG="$(awk -F'|' -v i="$id" '$1 == i { print $3 }' "$SVC_FILE") is now blocked for every device."
}

# ---------- 4.0: email alerts (uses the email set up in amtm) ----------
NOTIFYF="$ADDON_DIR/notify"
AMTM_MAIL=/jffs/addons/amtm/mail
nt_get() { grep -m1 "^$1=" "$NOTIFYF" 2> /dev/null | cut -d= -f2; }
mail_ready() { [ -f "$AMTM_MAIL/email.conf" ] && [ -f "$AMTM_MAIL/emailpw.enc" ]; }
mail_send() { # subject body  -> 0 sent
	mail_ready || return 2
	find_curl; c=""; for x in $CURLS; do c=$x; break; done; [ -n "$c" ] || return 4
	(
		. "$AMTM_MAIL/email.conf"
		pw=$(/usr/sbin/openssl aes-256-cbc $emailPwEnc -d -in "$AMTM_MAIL/emailpw.enc" -pass pass:ditbabot,isoi 2> /dev/null)
		[ -n "$pw" ] || exit 3
		{
			echo "From: \"DivUI on $(nvram get lan_hostname 2> /dev/null)\" <$FROM_ADDRESS>"
			echo "To: \"$TO_NAME\" <$TO_ADDRESS>"
			echo "Subject: $1"
			echo "Date: $(date -R 2> /dev/null)"
			echo "Content-Type: text/plain; charset=UTF-8"
			echo
			printf '%s\n' "$2"
		} > /tmp/divui.mail
		"$c" -s --max-time 40 --url "$PROTOCOL://$SMTP:$PORT" --mail-from "$FROM_ADDRESS" --mail-rcpt "$TO_ADDRESS" --upload-file /tmp/divui.mail --ssl-reqd --user "$USERNAME:$pw" $SSL_FLAG > /dev/null 2> /tmp/divui.mailerr
		r=$?; rm -f /tmp/divui.mail; exit $r
	)
}
# called by alert(): send bad/warn (and router start) alerts, at most one per message per 6 hours
notify_alert() { # level text
	[ "$(nt_get on)" = 1 ] || return 0
	case "$1" in bad | warn) ;; info) [ "$(nt_get boot)" = 1 ] || return 0 ;; *) return 0 ;; esac
	h=$(echo "$2" | md5sum | cut -c1-12); now=$(date +%s)
	last=$(grep -m1 "^$h " /tmp/divui.mailsent 2> /dev/null | cut -d' ' -f2)
	[ -n "$last" ] && [ $((now - last)) -lt 21600 ] && return 0
	{ grep -v "^$h " /tmp/divui.mailsent 2> /dev/null; echo "$h $now"; } > /tmp/divui.mailsent.tmp; mv -f /tmp/divui.mailsent.tmp /tmp/divui.mailsent
	( mail_send "DivUI: $2" "$(date '+%Y-%m-%d %H:%M') on $(nvram get lan_hostname 2> /dev/null)

$2

Open the router page, Tools > DivUI, for details." ) > /dev/null 2>&1 &
}
do_notify() { # "on,boot"  or "test"
	if [ "$1" = test ]; then
		mail_ready || { OK=false; MSG="Email is not set up yet. In SSH run amtm, choose em (email settings), then try again."; return; }
		mail_send "DivUI test email" "This is a test from DivUI on your router. Alerts will arrive like this."; r=$?
		case "$r" in
			0) MSG="Test email sent. Check your inbox." ;;
			3) OK=false; MSG="Could not read the email password saved by amtm. Re-enter it in amtm (em)." ;;
			*) OK=false; MSG="The email could not be sent (error $r: $(head -c 120 /tmp/divui.mailerr 2> /dev/null)). Check that amtm's own test email works." ;;
		esac
		return
	fi
	o=$(echo "$1" | cut -d, -f1 | tr -cd '01'); b=$(echo "$1" | cut -d, -f2 | tr -cd '01')
	printf 'on=%s\nboot=%s\n' "${o:-0}" "${b:-0}" > "$NOTIFYF"
	if [ "$o" = 1 ]; then MSG="Email alerts are on."; mail_ready || MSG="$MSG Set up email in amtm (em) so they can be sent."; else MSG="Email alerts are off."; fi
}

# ---------- 4.0: never leave missing files behind (the 3.3 crash) ----------
ensure_env() {
	mkdir -p "$WEB" 2> /dev/null
	if [ -d /opt/share ]; then mkdir -p "$DATA" "${LOGF%/*}" 2> /dev/null; [ -f "$LOGF" ] || : > "$LOGF" 2> /dev/null; fi
	return 0
}

# ---------- 2.7: verified DNS restarts, rollback, safe mode ----------
SAFEF=/tmp/divui.safemode
GOOD="$DATA/lastgood"
alert() { # level text
	mkdir -p "$DATA"
	echo "$(date '+%Y-%m-%d %H:%M')|$1|$2" >> "$DATA/alerts"
	tail -n 20 "$DATA/alerts" > "$DATA/alerts.tmp" && mv -f "$DATA/alerts.tmp" "$DATA/alerts"
	log "$2"
	notify_alert "$1" "$2"
}
# DNS is healthy when dnsmasq runs and answers a local name (works even with the internet down)
PROBEF="$ADDON_DIR/probe"
dns_answers() { nslookup "$1" 127.0.0.1 2> /dev/null | grep -q '^Name:'; }
# pick a local name this router's dnsmasq really answers; "none" = only check the process
dns_calibrate() {
	main_running || return 0
	for n in localhost "$(nvram get lan_hostname 2> /dev/null)" "$(nvram get computer_name 2> /dev/null)" router.asus.com; do
		[ -n "$n" ] || continue
		if dns_answers "$n"; then echo "$n" > "$PROBEF"; return 0; fi
	done
	echo none > "$PROBEF"
}
dns_ok() {
	main_running || return 1
	p=$(cat "$PROBEF" 2> /dev/null); [ -n "$p" ] || p=localhost
	[ "$p" = none ] && return 0
	dns_answers "$p"
}
# big rule sets can take a while to load: wait up to 45 s, but give up early if dnsmasq never starts
dns_ok_wait() {
	i=0
	while [ "$i" -lt 45 ]; do
		sleep 1; i=$((i + 1))
		dns_ok && return 0
		[ "$i" -ge 12 ] && ! main_running && return 1
	done
	return 1
}
# generated rule files, the Diversion lists DivUI edits, and DivUI's own settings (so the panel matches after a rollback)
CACHEF="$ADDON_DIR/cache"
good_files() { echo "$DATA/divui-block.hosts $DATA/divui-wild.conf $DATA/divui-services.conf $DATA/divui-safesearch.conf $ALLOW $AL_CONF $DENY $DL_CONF $SVC_ON $ENABLED $CUSTOM $SCHF $SSF $CACHEF"; }
save_good() {
	[ -d "$DATA" ] || return 0
	mkdir -p "$GOOD"; rm -f "$GOOD"/*
	for f in $(good_files); do [ -f "$f" ] && cp -f "$f" "$GOOD/$(echo "$f" | tr '/' '_')"; done
	date '+%Y-%m-%d %H:%M' > "$GOOD/.when"
}
restore_good() {
	[ -f "$GOOD/.when" ] || return 1
	for f in $(good_files); do
		k="$GOOD/$(echo "$f" | tr '/' '_')"
		if [ -f "$k" ]; then cat "$k" > "$f"; else case "$f" in "$DATA"/divui-* | "$ADDON_DIR"/*) rm -f "$f" ;; esac; fi
	done
	return 0
}
restart_dns() {
	service restart_dnsmasq > /dev/null 2>&1
	if dns_ok_wait; then [ -f "$SAFEF" ] || save_good; return 0; fi
	alert bad "DNS did not come back after a change. Restoring the last working setup."
	if restore_good; then
		service restart_dnsmasq > /dev/null 2>&1
		if dns_ok_wait; then alert warn "Restored the last working setup from $(cat "$GOOD/.when"). The last change was undone."; ROLLED=1; return 1; fi
	fi
	touch "$SAFEF"
	service restart_dnsmasq > /dev/null 2>&1
	if dns_ok_wait; then alert bad "Safe mode: DNS only works with DivUI's rules switched off. Open the Dashboard to try again."
	else alert bad "DNS is still not working, even with DivUI's rules off. Diversion or the router may need attention."
	fi
	return 1
}
safemode_off() {
	rm -f "$SAFEF"
	if restart_dns && [ ! -f "$SAFEF" ]; then MSG="DivUI rules are back on."; else OK=false; MSG="DNS still failed with DivUI's rules on, so safe mode stayed on."; fi
}

json_str() { printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g' | tr -d '\n\r'; }
set_req() { # id ok msg n skip bad
	printf '{"id":"%s","ok":%s,"msg":"%s","n":%s,"skip":%s,"bad":%s}' \
		"$1" "$2" "$(json_str "$3")" "${4:-0}" "${5:-0}" "${6:-0}" > "$REQ"
}

# ---------- actions ----------
do_edit() { # OP LST ITEMS
	f=$(list_path "$LST")
	if [ -z "$f" ] || [ ! -f "$f" ]; then OK=false; MSG="That list file was not found on the router."; return; fi
	mkdir -p "$ADDON_DIR/backup" && cp -f "$f" "$ADDON_DIR/backup/$LST.bak"
	good=/tmp/divui.items; : > "$good"; BAD=0
	printf '%s\n' "$ITEMS" | tr ',' '\n' | tr 'A-Z' 'a-z' | sed 's/^\*\.//' > /tmp/divui.raw
	while read -r d; do
		[ -z "$d" ] && continue
		if valid_domain "$d"; then echo "$d" >> "$good"; else BAD=$((BAD + 1)); fi
	done < /tmp/divui.raw
	N=0; SKIP=0
	if [ ! -s "$good" ]; then OK=false; MSG="No valid domains."; return; fi
	if [ "$OP" = add ]; then
		prefix=$(list_prefix "$f")
		list_domains "$f" > /tmp/divui.cur
		: > /tmp/divui.added
		ensure_nl "$f"
		while read -r d; do
			if grep -Fxq "$d" /tmp/divui.cur; then SKIP=$((SKIP + 1)); continue; fi
			if [ -n "$prefix" ]; then echo "$prefix $d"; else echo "$d"; fi >> "$f"
			echo "$d" >> /tmp/divui.cur; echo "$d" >> /tmp/divui.added; N=$((N + 1))
		done < "$good"
		case "$LST" in
			allow)
				conf_add "$AL_CONF" /tmp/divui.added "#"
				purge_from_hosts "$good"; purge_divui "$good" ;;
			deny)
				if [ -n "$DIV6" ]; then conf_add "$DL_CONF" /tmp/divui.added ""
				elif ! deny_is_active; then
					h=""; for x in $(active_hosts); do same_file "$x" "$DENY" || { h=$x; break; }; done
					[ -n "$h" ] && [ -f "$h" ] && [ -s /tmp/divui.added ] && { ensure_nl "$h"; sed 's/^/0.0.0.0 /' /tmp/divui.added >> "$h"; }
				fi ;;
		esac
		MSG="Added $N"
	else
		before=$(list_domains "$f" | wc -l | tr -d ' ')
		remove_domains "$good" "$f"
		after=$(list_domains "$f" | wc -l | tr -d ' ')
		N=$((before - after)); SKIP=$(( $(wc -l < "$good") - N ))
		[ "$LST" = allow ] && conf_remove "$AL_CONF" "$good" "#"
		[ "$LST" = deny ] && conf_remove "$DL_CONF" "$good" ""
		[ "$LST" = deny ] && [ -z "$DIV6" ] && ! deny_is_active && purge_from_hosts "$good"
		MSG="Removed $N"
	fi
	[ "$SKIP" -gt 0 ] && MSG="$MSG, $SKIP already handled"
	[ "$BAD" -gt 0 ] && MSG="$MSG, $BAD invalid"
	[ "$LST" = wc ] && MSG="$MSG. Wildcard changes apply at the next Diversion list update."
	restart_dns
	rm -f /tmp/divui.raw /tmp/divui.cur /tmp/divui.new /tmp/divui.added "$good"
}

do_test() {
	d=$(printf '%s' "$1" | tr 'A-Z' 'a-z' | sed 's#^[a-z]*://##; s#[/:?].*$##; s/^\*\.//')
	if ! valid_domain "$d"; then OK=false; MSG="That is not a valid domain."; return; fi
	ans=$(nslookup "$d" 127.0.0.1 2>&1 | awk '/^Name:/ { f = 1; next } f && /Address/ { sub(/^Address( [0-9]+)?:[[:space:]]*/, ""); print $1 }')
	inA=no; inD=no; inW=no; hit=""
	in_file "$ALLOW" "$d" && inA=yes
	in_file "$DENY" "$d" && inD=yes
	p=$d
	while :; do
		in_file "$WC" "$p" && { inW="yes ($p)"; break; }
		case "$p" in *.*.*) p=${p#*.} ;; *) break ;; esac
	done
	r=$(re_esc "$d")
	for h in $(active_hosts); do
		[ -f "$h" ] && grep -qiE "[[:space:]]$r([[:space:]]|\$)" "$h" && hit="$hit ${h##*/}"
	done
	lhit=$(source_hits "$d")
	svc_hits "$d"
	brule=""; arule=""
	if [ -n "$DIV6" ]; then
		echo "$d" > /tmp/divui.q; suffixes /tmp/divui.q > /tmp/divui.qs
		awk '{ print "server=/" $0 "/" }' /tmp/divui.qs > /tmp/divui.pb
		awk '{ print "server=/" $0 "/#" }' /tmp/divui.qs > /tmp/divui.pa
		longest() { sed 's#^[a-z]*=/##; s#/.*##' | awk '{ if (length($0) > length(b)) b = $0 } END { print b }'; }
		brule=$(cat "$BL_CONF" "$DL_CONF" 2> /dev/null | grep -xFf /tmp/divui.pb | longest)
		arule=$(cat "$AL_CONF" 2> /dev/null | grep -xFf /tmp/divui.pa | longest)
		rm -f /tmp/divui.q /tmp/divui.qs /tmp/divui.pb /tmp/divui.pa
		if [ -n "$brule" ]; then
			if [ "${#arule}" -ge "${#brule}" ]; then hit="yes (rule $brule), but allowed by rule $arule"; inA=yes
			else hit="yes (rule: $brule)"; fi
		fi
	fi
	verdict="NOT BLOCKED"
	if echo "$ans" | grep -qE '^(0\.0\.0\.0|::|127\.0\.0\.1)$'; then verdict="BLOCKED"
	elif [ -n "$brule" ] && [ "${#arule}" -lt "${#brule}" ]; then verdict="BLOCKED"
	elif [ -n "$SVCRULE" ] && [ "${#arule}" -lt "${#SVCRULE}" ]; then verdict="BLOCKED"
	elif [ -n "$lhit" ] && [ "$inA" = no ]; then verdict="BLOCKED"
	elif [ -z "$ans" ]; then verdict="NO ANSWER"
	fi
	{
		echo "DOMAIN|$d"
		echo "VERDICT|$verdict"
		echo "ANSWER|$(echo "$ans" | tr '\n' ' ')"
		echo "ALLOW|$inA"
		echo "DENY|$inD"
		echo "WC|$inW"
		echo "HOSTS|${hit:-no}"
		echo "LISTS|${lhit:-no}"
		echo "SERVICES|${SVCHIT:-no}"
	} > "$WEB/test.htm"
	MSG="$d is $(echo "$verdict" | tr 'A-Z' 'a-z')"
}

do_stats() {
	if [ ! -f "$LOGF" ]; then OK=false; MSG="DNS query logging is off in Diversion."; return; fi
	tail -n 30000 "$LOGF" > /tmp/divui.log
	{
		awk '$5 ~ /^query\[/ { q++ } / is (0\.0\.0\.0|::)$/ || ($5 == "config" && / is (NXDOMAIN|NODATA)/) { b++ } END { printf "Q|%d\nB|%d\n", q, b }' /tmp/divui.log
		awk '/ is (0\.0\.0\.0|::)$/ || ($5 == "config" && / is (NXDOMAIN|NODATA)/) { print ($5 == "config") ? $6 : $(NF - 2) }' /tmp/divui.log | sort | uniq -c | sort -rn | head -n 25 |
			awk '{ print "D|" $1 "|" $2 }'
		# most recent distinct blocked domains (newest first)
		awk '/ is (0\.0\.0\.0|::)$/ || ($5 == "config" && / is (NXDOMAIN|NODATA)/) { print $3 " " (($5 == "config") ? $6 : $(NF - 2)) }' /tmp/divui.log | tail -n 400 |
			awk '{ t[$2] = $1; o[$2] = NR } END { for (d in o) print o[d] " " t[d] " " d }' | sort -rn | head -n 40 |
			awk '{ print "R|" $2 "|" $3 }'
		awk '$5 ~ /^query\[/ { print $NF }' /tmp/divui.log | sort | uniq -c | sort -rn | head -n 10 |
			awk '{ print "C|" $1 "|" $2 }'
	} > "$WEB/stats.htm"
	rm -f /tmp/divui.log
	MSG="Activity updated"
}

do_rebuild() {
	cmd=$(rebuild_cmd)
	if [ -z "$cmd" ]; then OK=false; MSG="Diversion's update job was not found. Run it from amtm instead."; return; fi
	( sh -c "$cmd" > "$WEB/rebuild.htm" 2>&1; sleep 3; lock; detect; gen_status; unlock ) > /dev/null 2>&1 &
	MSG="Diversion list update started. It can take a minute or two."
}

# ---------- shared list helpers ----------
# remove domains (file $1, one per line) from list file $2, keeping comments
remove_domains() {
	[ -s "$1" ] && [ -f "$2" ] || return 0
	awk 'NR == FNR { rm[$0] = 1; next }
		/^[[:space:]]*(#|$)/ { print; next }
		{ d = ($1 ~ /^[0-9a-fA-F.:]+$/ && $1 ~ /[.:]/ && NF >= 2) ? $2 : $1; if (!(tolower(d) in rm)) print }' \
		"$1" "$2" > "$2.divui" && cat "$2.divui" > "$2"
	rm -f "$2.divui"
}
# add/remove "server=/domain/<suffix>" rules (Diversion 6 rule files)
conf_add() { # file domains-file suffix
	[ -n "$1" ] && [ -f "$1" ] && [ -s "$2" ] || return 0
	awk -v s="$3" '{ print "server=/" $0 "/" s }' "$2" > /tmp/divui.rules
	ensure_nl "$1"
	if [ -s "$1" ]; then grep -vxFf "$1" /tmp/divui.rules >> "$1"; else cat /tmp/divui.rules >> "$1"; fi
	rm -f /tmp/divui.rules
}
conf_remove() { # file domains-file suffix
	[ -n "$1" ] && [ -f "$1" ] && [ -s "$2" ] || return 0
	awk -v s="$3" '{ print "server=/" $0 "/" s }' "$2" > /tmp/divui.rules
	grep -vxFf /tmp/divui.rules "$1" > "$1.divui"; cat "$1.divui" > "$1"
	rm -f "$1.divui" /tmp/divui.rules
}
# lines of $1 not in $2 / lines of $1 also in $2
minus() { if [ -s "$2" ]; then grep -vxFf "$2" "$1"; else cat "$1"; fi; }
both() { if [ -s "$2" ] && [ -s "$1" ]; then grep -xFf "$2" "$1"; fi; }
# every parent of each domain (a.b.c -> a.b.c, b.c)
suffixes() { awk '{ d = $0; while (index(d, ".")) { print d; d = substr(d, index(d, ".") + 1) } }' "$1" | sort -u; }
# unblock domains in DivUI's own list files right away
purge_divui() {
	[ -s "$1" ] || return 0
	h="$DATA/divui-block.hosts"; w="$DATA/divui-wild.conf"
	if [ -s "$h" ]; then
		awk 'NR == FNR { rm[$0] = 1; next }
			NF < 2 { print; next }
			{ out = $1; k = 0; for (i = 2; i <= NF; i++) if (!($i in rm)) { out = out " " $i; k++ } if (k > 0) print out }' \
			"$1" "$h" > "$h.tmp" && mv -f "$h.tmp" "$h"
	fi
	if [ -s "$w" ]; then
		suffixes "$1" > /tmp/divui.sfx
		awk -F/ 'NR == FNR { rm[$0] = 1; next } !($2 in rm)' /tmp/divui.sfx "$w" > "$w.tmp" && mv -f "$w.tmp" "$w"
		rm -f /tmp/divui.sfx
	fi
	[ -f "$h" ] && [ -f "$w" ] && echo "$(awk '{ n += NF - 1 } END { print n + 0 }' "$h")|$(wc -l < "$w" | tr -d ' ')" > "$DATA/totals"
}

# ---------- 2.6: lean mode ----------
# Drops DivUI rules that already have no effect: domains Diversion blocks (Diversion 6 rules block
# subdomains too) and domains under a broader DivUI wildcard rule. Works on sorted files with a
# one-line memory, so it stays light even with hundreds of thousands of rules.
LEANF="$ADDON_DIR/lean"
lean_on() { [ "$(cat "$LEANF" 2> /dev/null)" != off ]; }
lean_dedupe() {
	LEAN_DIV=0; LEAN_SELF=0
	# tag: 1 = Diversion wildcard rule (never written), 2 = DivUI wildcard, 3 = DivUI exact
	{
		if [ -n "$DIV6" ]; then
			cat "$BL_CONF" "$DL_CONF" 2> /dev/null | sed -n 's#^server=/\([^/]*\)/$#\1#p' | awk '{ print $0 " 1" }'
		fi
		awk '{ print $0 " 2" }' "$DATA/wild.f"
		awk '{ print $0 " 3" }' "$DATA/exact.f"
	} | awk '{ n = split($1, p, "."); r = p[n]; for (i = n - 1; i >= 1; i--) r = r "!" p[i]; print r " " $2 }' |
		sort -t ' ' -k1,1 -k2,2n > "$DATA/lean.s"
	# reversed labels joined by "!" sort a parent directly before all of its subdomains
	awk -v wo="$DATA/wild.k" -v eo="$DATA/exact.k" -v so="$DATA/lean.n" '
	BEGIN { cov = ""; prev = "" }
	{
		name = $1; t = $2
		if (name == prev) { if (t != 1) { if (ct == 1) dd++; else ds++ } next }
		if (cov != "" && (name == cov || index(name, cov "!") == 1)) {
			if (t != 1) { if (ct == 1) dd++; else ds++ }
			prev = name; next
		}
		prev = name
		if (t == 1 || t == 2) { cov = name; ct = t } else { cov = "" }
		if (t == 1) next
		n = split(name, p, "!"); d = p[n]; for (i = n - 1; i >= 1; i--) d = d "." p[i]
		if (t == 2) print d > wo; else print d > eo
	}
	END { print dd + 0 " " ds + 0 > so }' "$DATA/lean.s"
	touch "$DATA/wild.k" "$DATA/exact.k"
	mv -f "$DATA/wild.k" "$DATA/wild.f"; mv -f "$DATA/exact.k" "$DATA/exact.f"
	LEAN_DIV=$(cut -d' ' -f1 "$DATA/lean.n" 2> /dev/null); LEAN_SELF=$(cut -d' ' -f2 "$DATA/lean.n" 2> /dev/null)
	rm -f "$DATA/lean.s" "$DATA/lean.n"
}
do_lean() {
	case "$1" in on | off) echo "$1" > "$LEANF" ;; *) OK=false; MSG="Bad setting"; return ;; esac
	if job_running; then OK=false; MSG="A block list update is running. Try again when it finishes."; return; fi
	start_job ""; MSG="Lean mode $1. Rebuilding lists in the background."
}
dns_mem() { p=$(main_pid); [ -n "$p" ] && awk '/^VmRSS:/ { printf "%d", $2 / 1024 }' "/proc/$p/status" 2> /dev/null; }

# ---------- curated lists ----------
# catalog line: id|kind|type|cat|rec|name|size|url|url2|desc
src_line() { cat "$CATALOG" "$CUSTOM" 2>/dev/null | grep -m1 "^$1|"; }
enabled_ids() { [ -f "$ENABLED" ] && tr '\n' ' ' < "$ENABLED"; }
is_enabled() { [ -f "$ENABLED" ] && grep -Fxq "$1" "$ENABLED"; }
job_running() { [ -f "$UPFLAG" ] && kill -0 "$(cat "$UPFLAG" 2>/dev/null)" 2>/dev/null; }
plog() { echo "$(date '+%H:%M:%S') $*" >> "$WEB/srclog.htm"; }

# old busybox ash has an unreliable "command -v", so test the files directly
find_curl() {
	CURLS=""
	for c in /opt/bin/curl /usr/sbin/curl /usr/bin/curl /bin/curl; do [ -x "$c" ] && CURLS="$CURLS $c"; done
}
# one download; REF (local file date) and ET (saved ETag) ask the server to skip it when nothing changed
curl_get() { # curl url out k
	if [ -n "$ET" ]; then
		"$1" -fsSL$4 --retry 2 --connect-timeout 20 --max-time 900 -A "DivUI/$VERSION" -D /tmp/divui.hdr -H "If-None-Match: $ET" ${REF:+-z "$REF"} -w '%{http_code}' -o "$3" "$2" 2> /tmp/divui.cerr
	else
		"$1" -fsSL$4 --retry 2 --connect-timeout 20 --max-time 900 -A "DivUI/$VERSION" -D /tmp/divui.hdr ${REF:+-z "$REF"} -w '%{http_code}' -o "$3" "$2" 2> /tmp/divui.cerr
	fi
}
fetch() { # url out   (sets FSAME=1 when the server says the list has not changed)
	rm -f "$2" /tmp/divui.hdr; FNOTE=""; FERR=""; FSAME=""
	find_curl
	[ -n "$CURLS" ] || { FERR="curl is not installed (run: opkg install curl ca-bundle)"; return 1; }
	for k in "" k; do
		for c in $CURLS; do
			code=$(curl_get "$c" "$1" "$2" "$k"); rc=$?
			if [ "$rc" = 0 ] && [ "$code" = 304 ]; then FSAME=1; return 0; fi
			if [ "$rc" = 0 ] && [ -s "$2" ]; then [ -n "$k" ] && FNOTE=" (certificate not checked)"; return 0; fi
			[ -z "$k" ] && FERR="${c##*/} error $rc: $(head -n 1 /tmp/divui.cerr | cut -c1-120)"
		done
	done
	return 1
}
fetch_etag() { grep -i '^etag:' /tmp/divui.hdr 2> /dev/null | tail -n 1 | cut -d' ' -f2- | tr -d '\r'; }

# turn any common list format into one clean domain per line
parse_list() {
	head -c 400 "$1" | grep -qi '<html' && return 0
	awk '
	{ sub(/\r$/, ""); sub(/^[[:space:]]+/, "") }
	/^(#|!|\[|@@)/ || NF == 0 { next }
	{
		sub(/[[:space:]]#.*$/, "")
		n = 0
		if ($1 ~ /^(0\.0\.0\.0|127\.0\.0\.1|::1?|::|0)$/) { for (i = 2; i <= NF; i++) c[++n] = $i }
		else if ($1 ~ /^(address|local|server)=\//) { split($1, p, "/"); c[++n] = p[2] }
		else if ($1 ~ /^\|\|/) {
			d = $1; sub(/^\|\|/, "", d)
			if (index(d, "$")) { m = substr(d, index(d, "$") + 1); if (m !~ /^(important|third-party|3p|all|document|doc)(,(important|third-party|3p|all|document|doc))*$/) next }
			sub(/\^.*$/, "", d); if (d ~ /[\/*]/) next
			c[++n] = d
		}
		else if (NF == 1) c[++n] = $1
		for (i = 1; i <= n; i++) {
			d = tolower(c[i]); sub(/^\*\./, "", d); sub(/^\./, "", d); sub(/\.$/, "", d)
			if (length(d) <= 253 && d ~ /^[a-z0-9_]([a-z0-9_-]*[a-z0-9_])?(\.[a-z0-9_]([a-z0-9_-]*[a-z0-9_])?)+$/ && d !~ /^[0-9.]+$/ && d !~ /^(localhost\.localdomain|local|broadcasthost|ip6-[a-z]+)$/) print d
		}
	}' "$1" | sort -u
}

# merge enabled lists into DivUI's files (no downloads)
build_sources() {
	mkdir -p "$DATA/src"
	: > "$DATA/allow_src.txt"; : > "$DATA/exact.txt"; : > "$DATA/wild.txt"
	for id in $(enabled_ids); do
		line=$(src_line "$id"); [ -n "$line" ] || continue
		kind=$(echo "$line" | cut -d'|' -f2); type=$(echo "$line" | cut -d'|' -f3)
		f="$DATA/src/$id.txt"; [ -s "$f" ] || continue
		if [ "$type" = allow ]; then cat "$f" >> "$DATA/allow_src.txt"
		elif [ "$kind" = wild ]; then cat "$f" >> "$DATA/wild.txt"
		else cat "$f" >> "$DATA/exact.txt"
		fi
	done
	sort -u "$DATA/allow_src.txt" > "$DATA/a.tmp" && mv -f "$DATA/a.tmp" "$DATA/allow_src.txt"
	sync_allow
	list_domains "$ALLOW" > "$DATA/allow_all.txt"
	suffixes "$DATA/allow_all.txt" > "$DATA/allow_sfx.txt"
	# temp files only: /dev/stdin is missing on some router firmware
	sort -u "$DATA/exact.txt" > "$DATA/exact.s"; minus "$DATA/exact.s" "$DATA/allow_all.txt" > "$DATA/exact.f"
	sort -u "$DATA/wild.txt" > "$DATA/wild.s"; minus "$DATA/wild.s" "$DATA/allow_sfx.txt" > "$DATA/wild.f"
	re=$(wc -l < "$DATA/exact.f" | tr -d ' '); rw=$(wc -l < "$DATA/wild.f" | tr -d ' ')
	if lean_on; then lean_dedupe; fi
	awk '{ l = l " " $0; n++; if (n == 8) { print "0.0.0.0" l; l = ""; n = 0 } } END { if (n) print "0.0.0.0" l }' "$DATA/exact.f" > "$DATA/divui-block.hosts.tmp"
	awk '{ print "local=/" $0 "/" }' "$DATA/wild.f" > "$DATA/divui-wild.conf.tmp"
	ke=$(wc -l < "$DATA/exact.f" | tr -d ' '); kw=$(wc -l < "$DATA/wild.f" | tr -d ' ')
	echo "$re|$rw|$ke|$kw|$LEAN_DIV|$LEAN_SELF" > "$DATA/lean"
	mv -f "$DATA/divui-block.hosts.tmp" "$DATA/divui-block.hosts"
	mv -f "$DATA/divui-wild.conf.tmp" "$DATA/divui-wild.conf"
	e=$(awk '{ n += NF - 1 } END { print n + 0 }' "$DATA/divui-block.hosts")
	w=$(wc -l < "$DATA/divui-wild.conf" | tr -d ' ')
	echo "$e|$w" > "$DATA/totals"
	rm -f "$DATA/exact.txt" "$DATA/wild.txt" "$DATA/exact.s" "$DATA/exact.f" "$DATA/wild.s" "$DATA/wild.f"
}

# keep Diversion's allowlist in step with the enabled allowlists
sync_allow() {
	[ -n "$ALLOW" ] && [ -f "$ALLOW" ] || return 0
	prev="$DATA/allow_added.txt"; new="$DATA/allow_src.txt"
	[ -f "$prev" ] || : > "$prev"
	minus "$prev" "$new" > "$DATA/a_rm.txt"
	remove_domains "$DATA/a_rm.txt" "$ALLOW"
	conf_remove "$AL_CONF" "$DATA/a_rm.txt" "#"
	list_domains "$ALLOW" > "$DATA/a_cur.txt"
	minus "$new" "$DATA/a_cur.txt" > "$DATA/a_add.txt"
	if [ -s "$DATA/a_add.txt" ]; then
		prefix=$(list_prefix "$ALLOW"); ensure_nl "$ALLOW"
		if [ -n "$prefix" ]; then sed "s/^/$prefix /" "$DATA/a_add.txt"; else cat "$DATA/a_add.txt"; fi >> "$ALLOW"
		purge_from_hosts "$DATA/a_add.txt"
		conf_add "$AL_CONF" "$DATA/a_add.txt" "#"
	fi
	{ both "$prev" "$new"; cat "$DATA/a_add.txt"; } | sort -u > "$DATA/a.tmp" && mv -f "$DATA/a.tmp" "$prev"
	rm -f "$DATA/a_rm.txt" "$DATA/a_cur.txt" "$DATA/a_add.txt"
}

# background worker: download the given ids, then rebuild and reload DNS
src_job() {
	echo $$ > "$UPFLAG"; CHANGED=""
	# no downloads asked for (a list was turned on from cache, or off): just rebuild
	[ -z "$1" ] && CHANGED=1
	mkdir -p "$DATA/src" "$WEB"
	: > "$WEB/srclog.htm"
	for id in $1; do
		line=$(src_line "$id"); [ -n "$line" ] || continue
		name=$(echo "$line" | cut -d'|' -f6); url=$(echo "$line" | cut -d'|' -f8); url2=$(echo "$line" | cut -d'|' -f9)
		old=$(cut -d'|' -f1 "$DATA/src/$id.meta" 2>/dev/null)
		plog "Downloading $name"
		ok=""; REF=""; ET=""
		if [ -s "$DATA/src/$id.txt" ]; then REF="$DATA/src/$id.txt"; ET=$(cat "$DATA/src/$id.etag" 2> /dev/null); fi
		if fetch "$url" "$DATA/dl.tmp" || { [ -n "$url2" ] && { ET=""; fetch "$url2" "$DATA/dl.tmp"; }; }; then
			if [ -n "$FSAME" ]; then
				echo "${old:-0}|$(date '+%Y-%m-%d %H:%M')|1|OK, unchanged" > "$DATA/src/$id.meta"
				touch "$DATA/src/$id.txt"
				plog "  Unchanged since the last download"; ok=1
				rm -f "$DATA/dl.tmp"; continue
			fi
			et=$(fetch_etag)
			if [ -n "$et" ]; then echo "$et" > "$DATA/src/$id.etag"; else rm -f "$DATA/src/$id.etag"; fi
			parse_list "$DATA/dl.tmp" > "$DATA/src/$id.new"
			n=$(wc -l < "$DATA/src/$id.new" | tr -d ' ')
			if [ "$n" -gt 0 ] && [ -s "$DATA/src/$id.txt" ] && [ "$(md5sum < "$DATA/src/$id.new")" = "$(md5sum < "$DATA/src/$id.txt")" ]; then
				rm -f "$DATA/src/$id.new"; touch "$DATA/src/$id.txt"
				echo "$n|$(date '+%Y-%m-%d %H:%M')|1|OK, unchanged$FNOTE" > "$DATA/src/$id.meta"
				plog "  Unchanged ($n domains)"; ok=1
			elif [ "$n" -gt 0 ]; then
				mv -f "$DATA/src/$id.new" "$DATA/src/$id.txt"
				echo "$n|$(date '+%Y-%m-%d %H:%M')|1|OK$FNOTE" > "$DATA/src/$id.meta"
				plog "  $n domains$FNOTE"; ok=1; CHANGED=1
			else
				plog "  The download had no usable domains"
				echo "${old:-0}|$(date '+%Y-%m-%d %H:%M')|0|Download had no usable domains" > "$DATA/src/$id.meta"
			fi
		else
			plog "  Download failed: $FERR"
			echo "${old:-0}|$(date '+%Y-%m-%d %H:%M')|0|Download failed: $(echo "$FERR" | tr -d '|')" > "$DATA/src/$id.meta"
		fi
		rm -f "$DATA/dl.tmp" "$DATA/src/$id.new"
	done
	ssold=$(md5sum < "$DATA/divui-safesearch.conf" 2> /dev/null)
	[ -s "$SSF" ] && { plog "Refreshing Safe Search addresses"; ss_build || plog "  could not refresh (kept previous)"; }
	[ "$(md5sum < "$DATA/divui-safesearch.conf" 2> /dev/null)" != "$ssold" ] && CHANGED=1
	if [ -n "$CHANGED" ]; then
		plog "Building lists"
		lock; detect; build_sources; unlock
		plog "Reloading DNS"
		restart_dns
		plog "Done"
	else
		plog "Nothing changed, so DNS was not restarted"
	fi
	[ -s "$DEVRF" ] && prof_used strict && { prof_start strict || alert warn "The Strict profile could not restart after the update."; fw_apply; }
	rm -f "$UPFLAG"
	lock; detect; gen_status; gen_sources; gen_services; unlock
}
start_job() { sh "$0" job "$1" > /dev/null 2>&1 & sleep 1; }

src_toggle() { # op id
	id=$2
	case "$id" in '' | *[!a-z0-9_]*) OK=false; MSG="Bad list id"; return ;; esac
	[ -n "$(src_line "$id")" ] || { OK=false; MSG="Unknown list"; return; }
	[ -d /opt/share ] || { OK=false; MSG="The USB drive (/opt) is not mounted."; return; }
	if job_running; then OK=false; MSG="An update is running. Try again when it finishes."; return; fi
	touch "$ENABLED"
	grep -Fxv "$id" "$ENABLED" > "$ENABLED.tmp"; mv -f "$ENABLED.tmp" "$ENABLED"
	if [ "$1" = src_on ]; then
		echo "$id" >> "$ENABLED"
		if [ -s "$DATA/src/$id.txt" ]; then start_job ""; else start_job "$id"; fi
		MSG="Turning on. This can take a minute."
	else
		start_job ""; MSG="Turning off"
	fi
}
src_update_all() {
	[ -d /opt/share ] || { OK=false; MSG="The USB drive (/opt) is not mounted."; return; }
	if job_running; then OK=false; MSG="An update is already running."; return; fi
	ids=$(enabled_ids)
	[ -n "$ids" ] || { OK=false; MSG="No lists are turned on."; return; }
	start_job "$ids"; MSG="Updating all lists that are on"
}
src_sched() {
	case "$1" in daily | weekly | off) echo "$1" > "$SCHED" ;; *) OK=false; MSG="Bad schedule"; return ;; esac
	apply_schedule; MSG="Automatic updates: $1"
}
apply_schedule() {
	s=$(cat "$SCHED" 2>/dev/null); [ -n "$s" ] || s=daily
	cru d divui_update 2> /dev/null
	case "$s" in
		daily) cru a divui_update "40 4 * * * $ADDON_DIR/divui.sh update" ;;
		weekly) cru a divui_update "40 4 * * 0 $ADDON_DIR/divui.sh update" ;;
	esac
}
urldecode() {
	# no awk user functions: old busybox awk does not support them
	printf '%s' "$1" | awk '
	{ s = $0; o = ""
	  while (match(s, /%[0-9A-Fa-f][0-9A-Fa-f]/)) {
		h = toupper(substr(s, RSTART + 1, 2))
		v = (index("0123456789ABCDEF", substr(h, 1, 1)) - 1) * 16 + index("0123456789ABCDEF", substr(h, 2, 1)) - 1
		o = o substr(s, 1, RSTART - 1) sprintf("%c", v); s = substr(s, RSTART + 3)
	  }
	  printf "%s", o s }'
}
src_add() { # type  "kind,name,url" (name/url percent-encoded)
	type=$1
	kind=$(echo "$2" | cut -d, -f1); name=$(urldecode "$(echo "$2" | cut -d, -f2)"); url=$(urldecode "$(echo "$2" | cut -d, -f3)")
	case "$type" in block | allow) ;; *) OK=false; MSG="Bad list type"; return ;; esac
	case "$kind" in exact | wild) ;; *) OK=false; MSG="Bad list format"; return ;; esac
	name=$(printf '%s' "$name" | tr -cd 'A-Za-z0-9 ._()&+-' | cut -c1-60)
	[ -n "$name" ] || name="Custom list"
	if ! printf '%s' "$url" | grep -qE '^https?://[A-Za-z0-9._~:/?#@!&()*+,;=%-]+$'; then OK=false; MSG="That URL is not valid."; return; fi
	id="c$(date +%s | tail -c 7)"
	echo "$id|$kind|$type|Custom lists|0|$name|?|$url||Added by you" >> "$CUSTOM"
	echo "$id" >> "$ENABLED"
	if job_running; then MSG="Added. It will download on the next update."; else start_job "$id"; MSG="Added. Downloading now."; fi
}
src_del() {
	id=$1
	case "$id" in c[0-9]*) ;; *) OK=false; MSG="Only your own lists can be deleted"; return ;; esac
	if job_running; then OK=false; MSG="An update is running. Try again when it finishes."; return; fi
	grep -v "^$id|" "$CUSTOM" > "$CUSTOM.tmp"; mv -f "$CUSTOM.tmp" "$CUSTOM"
	[ -f "$ENABLED" ] && { grep -Fxv "$id" "$ENABLED" > "$ENABLED.tmp"; mv -f "$ENABLED.tmp" "$ENABLED"; }
	rm -f "$DATA/src/$id.txt" "$DATA/src/$id.meta"
	start_job ""; MSG="List deleted"
}
# which enabled block lists contain this domain
source_hits() {
	d=$1; out=""
	echo "$d" > /tmp/divui.q; suffixes /tmp/divui.q > /tmp/divui.qs
	for id in $(enabled_ids); do
		line=$(src_line "$id"); [ -n "$line" ] || continue
		[ "$(echo "$line" | cut -d'|' -f3)" = block ] || continue
		f="$DATA/src/$id.txt"; [ -s "$f" ] || continue
		if [ "$(echo "$line" | cut -d'|' -f2)" = wild ]; then
			grep -qxFf /tmp/divui.qs "$f" && out="$out, $(echo "$line" | cut -d'|' -f6)"
		else
			grep -qxF "$d" "$f" && out="$out, $(echo "$line" | cut -d'|' -f6)"
		fi
	done
	rm -f /tmp/divui.q /tmp/divui.qs
	echo "${out#, }"
}
gen_sources() {
	mkdir -p "$WEB"
	sch=$(cat "$SCHED" 2> /dev/null); [ -n "$sch" ] || sch=daily
	up=false; job_running && up=true
	dok=false; [ -d /opt/share ] && dok=true
	{
		printf '{"updating":%s,"data_ok":%s,"schedule":"%s","totals":"%s","sources":[' "$up" "$dok" "$sch" "$(cat "$DATA/totals" 2> /dev/null)"
		first=1
		cat "$CATALOG" "$CUSTOM" 2> /dev/null | while IFS='|' read -r id kind type cat rec name size url url2 desc; do
			[ -n "$id" ] || continue
			on=false; is_enabled "$id" && on=true
			meta=$(cat "$DATA/src/$id.meta" 2> /dev/null)
			cnt=$(echo "$meta" | cut -d'|' -f1); when=$(echo "$meta" | cut -d'|' -f2)
			ok=$(echo "$meta" | cut -d'|' -f3); msg=$(echo "$meta" | cut -d'|' -f4)
			[ "$first" = 1 ] || printf ','
			first=0
			printf '{"id":"%s","kind":"%s","type":"%s","cat":"%s","rec":%s,"name":"%s","size":"%s","desc":"%s","url":"%s","on":%s,"count":%s,"updated":"%s","ok":%s,"msg":"%s"}' \
				"$id" "$kind" "$type" "$(json_str "$cat")" "${rec:-0}" "$(json_str "$name")" "$(json_str "$size")" "$(json_str "$desc")" "$(json_str "$url")" \
				"$on" "${cnt:-0}" "$when" "$([ "$ok" = 0 ] && echo false || echo true)" "$(json_str "$msg")"
		done
		printf ']}\n'
	} > "$WEB/sources.htm.tmp$$" && mv -f "$WEB/sources.htm.tmp$$" "$WEB/sources.htm"
}
# called by /jffs/scripts/dnsmasq.postconf whenever dnsmasq starts
do_postconf() {
	[ -n "$1" ] && [ -f "$1" ] || return 0
	sed -i -e '/divui-block\.hosts/d' -e '/divui-wild\.conf/d' -e '/divui-services\.conf/d' -e '/divui-safesearch\.conf/d' -e '/use-application-dns\.net/d' "$1"
	# the router kills every dnsmasq when it restarts DNS, including the per-device ones:
	# send those devices to the main DNS right away, and bring their profile back once DNS is up
	if [ -s "$DEVRF" ]; then
		iptables -t nat -F DIVUI_DNS 2> /dev/null
		sh "$0" profkeep > /dev/null 2>&1 &
	fi
	# query logging: full log on the USB drive, counting in RAM, or off
	sed -i -e '/^[[:space:]]*log-queries/d' -e '/^[[:space:]]*log-facility=.*divui-q\.log/d' "$1"
	case "$(log_want_state)" in
		full)
			grep -q '^[[:space:]]*log-facility=' "$1" || { mkdir -p "${LOGF%/*}"; echo "log-facility=$LOGF" >> "$1"; }
			echo "log-queries" >> "$1"
			;;
		count)
			sed -i '/^[[:space:]]*log-facility=/d' "$1"
			echo "log-facility=$QLOG" >> "$1"; echo "log-queries" >> "$1"
			grep -q '^[[:space:]]*log-async' "$1" || echo "log-async" >> "$1"
			;;
	esac
	[ -f "$SAFEF" ] && return 0
	[ "$(fd_get dns)" = 1 ] && echo "server=/use-application-dns.net/" >> "$1"
	cs=$(cat "$CACHEF" 2> /dev/null | tr -cd '0-9')
	if [ -n "$cs" ] && [ "$cs" -gt 0 ]; then sed -i '/^[[:space:]]*cache-size=/d' "$1"; echo "cache-size=$cs" >> "$1"; fi
	# Safe Search stays on even while blocking is paused
	[ -s "$DATA/divui-safesearch.conf" ] && echo "conf-file=$DATA/divui-safesearch.conf" >> "$1"
	if is_paused; then
		grep -vE '^[[:space:]]*(conf-file|addn-hosts)=.*/diversion/' "$1" > "$1.divui"; cat "$1.divui" > "$1"; rm -f "$1.divui"
		return 0
	fi
	[ -s "$DATA/divui-block.hosts" ] && echo "addn-hosts=$DATA/divui-block.hosts" >> "$1"
	[ -s "$DATA/divui-wild.conf" ] && echo "conf-file=$DATA/divui-wild.conf" >> "$1"
	[ -s "$DATA/divui-services.conf" ] && echo "conf-file=$DATA/divui-services.conf" >> "$1"
	return 0
}

# ---------- service blocking ----------
# services.txt: id|category|name|flag|note|domain,domain,...   flag: "", partial, list:<source id>
svc_build() {
	mkdir -p "$DATA"
	[ -f "$SVC_ON" ] || : > "$SVC_ON"
	{ cat "$SVC_ON"; sched_active; } | sort -u > /tmp/divui.svceff
	awk -F'|' 'NR == FNR { on[$0] = 1; next } ($1 in on) && $4 !~ /^list:/ { n = split($6, a, ","); for (i = 1; i <= n; i++) if (a[i] != "") print a[i] }' \
		/tmp/divui.svceff "$SVC_FILE" | sort -u > "$DATA/svc.d"
	rm -f /tmp/divui.svceff
	awk 'NF { print "server=/" $0 "/" }' "$DATA/svc.d" > "$DATA/divui-services.conf.tmp"
	mv -f "$DATA/divui-services.conf.tmp" "$DATA/divui-services.conf"
	rm -f "$DATA/svc.d"
}
svc_commit() {
	[ -d /opt/share ] || { OK=false; MSG="The USB drive (/opt) is not mounted."; return; }
	[ -f "$SVC_FILE" ] || { OK=false; MSG="Service catalogue missing. Reinstall DivUI."; return; }
	if job_running; then OK=false; MSG="A block list update is running. Try again when it finishes."; return; fi
	[ -f /tmp/divui.svcnew ] || : > /tmp/divui.svcnew
	tr ',' '\n' < /tmp/divui.svcnew | grep -E '^[a-z0-9_]+$' | sort -u > /tmp/divui.svcsel
	awk -F'|' 'NR == FNR { sel[$0] = 1; next } ($1 in sel) && $4 !~ /^list:/ { print $1 }' /tmp/divui.svcsel "$SVC_FILE" > "$SVC_ON"
	# list-type entries switch block lists on/off (the block list switch is the single source of truth)
	touch "$ENABLED"; need=""; lchg=""
	awk -F'|' '$4 ~ /^list:/ { print $1 "|" substr($4, 6) }' "$SVC_FILE" > /tmp/divui.svclist
	while IFS='|' read -r sid src; do
		if grep -Fxq "$sid" /tmp/divui.svcsel; then
			if ! is_enabled "$src"; then echo "$src" >> "$ENABLED"; lchg=1; [ -s "$DATA/src/$src.txt" ] || need="$need $src"; fi
		elif is_enabled "$src"; then
			grep -Fxv "$src" "$ENABLED" > "$ENABLED.tmp"; mv -f "$ENABLED.tmp" "$ENABLED"; lchg=1
		fi
	done < /tmp/divui.svclist
	rm -f /tmp/divui.svcnew /tmp/divui.svcsel /tmp/divui.svclist
	svc_build
	n=$(wc -l < "$SVC_ON" | tr -d ' ')
	if [ -n "$lchg" ]; then start_job "$need"; MSG="Saved. $n services blocked. Updating block lists in the background."
	else restart_dns; MSG="Saved. $n services blocked."
	fi
}
# which blocked services cover this domain; sets SVCHIT (names) and SVCRULE (longest matching domain)
svc_hits() {
	SVCHIT=""; SVCRULE=""
	[ -s "$SVC_ON" ] && [ -f "$SVC_FILE" ] || return 0
	r=$(awk -F'|' -v q="$1" 'NR == FNR { on[$0] = 1; next }
		($1 in on) && $4 !~ /^list:/ {
			n = split($6, a, ","); for (i = 1; i <= n; i++) {
				d = a[i]; if (d == "") continue
				if (q == d || (length(q) > length(d) && substr(q, length(q) - length(d)) == "." d)) {
					if (!($3 in seen)) { if (names != "") names = names ", "; names = names $3; seen[$3] = 1 }
					if (length(d) > length(best)) best = d
				}
			}
		}
		END { print best "|" names }' "$SVC_ON" "$SVC_FILE")
	SVCRULE=${r%%|*}; SVCHIT=${r#*|}
}
gen_services() {
	mkdir -p "$WEB"
	if [ ! -f "$SVC_FILE" ]; then echo '{"services":[],"on":[],"rules":0,"conflicts":[]}' > "$WEB/services.htm"; return; fi
	cat "$ENABLED" > /tmp/divui.en 2> /dev/null || : > /tmp/divui.en
	cat "$SVC_ON" > /tmp/divui.so 2> /dev/null || : > /tmp/divui.so
	list_domains "$ALLOW" > /tmp/divui.al 2> /dev/null || : > /tmp/divui.al
	rules=0; [ -f "$DATA/divui-services.conf" ] && rules=$(wc -l < "$DATA/divui-services.conf" | tr -d ' ')
	# catalogue text is checked at build time (no quotes or backslashes), and allowlist entries are plain
	# domains, so nothing needs escaping. No awk user functions: old busybox awk lacks them.
	awk -F'|' -v rules="$rules" '
	FILENAME == ARGV[1] { en[$0] = 1; next }
	FILENAME == ARGV[2] { so[$0] = 1; next }
	FILENAME == ARGV[3] { al[++na] = $0; next }
	{
		on = 0
		if ($4 ~ /^list:/) { k = substr($4, 6); if (k in en) on = 1 }
		else { k = $1; if (k in so) on = 1 }
		n = 0
		if ($6 != "") n = split($6, a, ",")
		if (on && $4 !~ /^list:/) for (i = 1; i <= n; i++) dom[a[i]] = $3
		if (on) { if (onl != "") onl = onl ","; onl = onl "\"" $1 "\"" }
		item = "{\"id\":\"" $1 "\",\"cat\":\"" $2 "\",\"name\":\"" $3 "\",\"flag\":\"" $4 "\",\"note\":\"" $5 "\",\"n\":" n "}"
		if (svc != "") svc = svc ","; svc = svc item
	}
	END {
		nc = 0
		for (j = 1; j <= na && nc < 25; j++) {
			x = al[j]; hit = ""
			while (x != "") {
				if (x in dom) { hit = dom[x]; break }
				p = index(x, "."); if (p == 0) break
				x = substr(x, p + 1)
			}
			if (hit != "") { if (cf != "") cf = cf ","; cf = cf "\"" al[j] " (" hit ")\""; nc++ }
		}
		printf "{\"rules\":%d,\"on\":[%s],\"conflicts\":[%s],\"services\":[%s]}\n", rules, onl, cf, svc
	}' /tmp/divui.en /tmp/divui.so /tmp/divui.al "$SVC_FILE" > "$WEB/services.htm.tmp$$" && mv -f "$WEB/services.htm.tmp$$" "$WEB/services.htm"
	rm -f /tmp/divui.en /tmp/divui.so /tmp/divui.al
}

# ---------- 2.5: device names ----------
# Writes ip|name|mac lines. Names: router client list first, then DHCP host names.
# device list: ip|name|mac|maker|profile   (names: router client list > network map > DHCP; maker: built-in table > network map)
OUIF="$ADDON_DIR/oui.txt"
NAMESF="$ADDON_DIR/names"     # MAC|url-encoded name  (names given in DivUI)
do_dname() { # "MAC=url-encoded name" (empty name = forget)
	m=$(echo "${1%%=*}" | tr 'abcdef' 'ABCDEF' | tr -cd '0-9A-F:'); nm=$(echo "${1#*=}" | tr -cd 'A-Za-z0-9%._~-' | cut -c1-150)
	echo "$m" | grep -qE '^([0-9A-F]{2}:){5}[0-9A-F]{2}$' || { OK=false; MSG="Unknown device."; return; }
	{ grep -v "^$m|" "$NAMESF" 2> /dev/null; [ -n "$nm" ] && echo "$m|$nm"; } > "$NAMESF.tmp"
	mv -f "$NAMESF.tmp" "$NAMESF"; [ -s "$NAMESF" ] || rm -f "$NAMESF"
	if [ -n "$nm" ]; then MSG="Device renamed."; else MSG="Device name removed. It uses the router's name again."; fi
	gen_devices
}
gen_devices() {
	mkdir -p "$WEB"
	nvram get custom_clientlist 2> /dev/null | tr '<' '\n' | awk -F'>' 'NF >= 2 && $2 ~ /:/ { print toupper($2) "|" $1 }' > /tmp/divui.cn
	if [ -f /jffs/nmp_cl_json.js ]; then
		awk '{ gsub(/\},"/, "}\n\""); print }' /jffs/nmp_cl_json.js | awk '
		match($0, /"[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f:]+"/) {
			m = toupper(substr($0, RSTART + 1, 17)); nm = ""; vd = ""
			if (match($0, /"name":"[^"]*"/)) nm = substr($0, RSTART + 8, RLENGTH - 9)
			if (match($0, /"vendor":"[^"]*"/)) vd = substr($0, RSTART + 10, RLENGTH - 11)
			print m "|" nm "|" vd
		}' > /tmp/divui.nm
	else
		: > /tmp/divui.nm
	fi
	cat "$OUIF" > /tmp/divui.oui 2> /dev/null || : > /tmp/divui.oui
	cat "$DEVRF" > /tmp/divui.dr 2> /dev/null || : > /tmp/divui.dr
	cat /var/lib/misc/dnsmasq.leases > /tmp/divui.ls 2> /dev/null || : > /tmp/divui.ls
	cat /proc/net/arp > /tmp/divui.arp 2> /dev/null || : > /tmp/divui.arp
	awk -F'|' '
	FILENAME == ARGV[1] { if (substr($0, 1, 1) == "#") { sp = index($0, " "); vn[substr($0, 2, sp - 2)] = substr($0, sp + 1) } else { sp = index($0, " "); ou[substr($0, 1, sp - 1)] = substr($0, sp + 1) } next }
	FILENAME == ARGV[2] { cn[$1] = $2; next }
	FILENAME == ARGV[3] { nn[$1] = $2; nv[$1] = $3; next }
	FILENAME == ARGV[4] { pf[$1] = $2; pp[$1] = $3; next }
	FILENAME == ARGV[5] { split($0, f, " "); m = toupper(f[2]); ipm[f[3]] = m; hn[f[3]] = f[4]; next }
	FILENAME == ARGV[6] { split($0, f, " "); if (f[1] ~ /^[0-9.]+$/ && f[4] != "00:00:00:00:00:00" && f[6] ~ /^br/) { if (!(f[1] in ipm)) ipm[f[1]] = toupper(f[4]) } next }
	END {
		print "127.0.0.1|Router|||"
		n = 0
		for (a in ipm) { n++; IP[n] = a; MC[n] = ipm[a]; seen[ipm[a]] = 1 }
		for (m in pf) if (!(m in seen)) { n++; IP[n] = "-"; MC[n] = m }
		for (i = 1; i <= n; i++) {
			a = IP[i]; m = MC[i]; nm = ""; vd = ""
			if ((m in cn) && cn[m] != "") nm = cn[m]
			else if ((m in nn) && nn[m] != "" && nn[m] != m) nm = nn[m]
			else if ((a in hn) && hn[a] != "*") nm = hn[a]
			p6 = substr(m, 1, 2) substr(m, 4, 2) substr(m, 7, 2)
			if (p6 in ou) vd = vn[ou[p6]]
			else if ((m in nv) && nv[m] != "") vd = nv[m]
			else if (substr(m, 2, 1) ~ /[26AE]/) vd = "Private Wi-Fi address"
			gsub(/\|/, "/", nm)
			print a "|" nm "|" m "|" vd "|" pf[m] "|" pp[m]
		}
	}' /tmp/divui.oui /tmp/divui.cn /tmp/divui.nm /tmp/divui.dr /tmp/divui.ls /tmp/divui.arp | tr -d '\r' > "$WEB/devices.htm"
	rm -f /tmp/divui.cn /tmp/divui.nm /tmp/divui.oui /tmp/divui.dr /tmp/divui.ls /tmp/divui.arp
	cat "$PEOPLEF" > "$WEB/people.htm" 2> /dev/null || : > "$WEB/people.htm"
	cat "$NAMESF" > "$WEB/names.htm" 2> /dev/null || : > "$WEB/names.htm"
	cat "$BEDF" > "$WEB/bedtime.htm" 2> /dev/null || : > "$WEB/bedtime.htm"
	{ cat "$FOCUSF" 2> /dev/null; echo "c|$(grep -m1 '^cats=' "$FOCUSC" 2> /dev/null | cut -d= -f2)|$([ -f "$FOCUSC" ] && echo set)"; } > "$WEB/focus.htm"
}

# ---------- 2.5: live query log ----------
do_qlog() { # "ip,text,mode"
	ip=$(echo "$1" | cut -d, -f1 | tr -cd '0-9.')
	q=$(echo "$1" | cut -d, -f2 | tr -cd 'a-z0-9._-')
	mode=$(echo "$1" | cut -d, -f3 | tr -cd 'a-z')
	if ! log_active; then OK=false; MSG="The full query log is off. Turn it on for an hour above."; return; fi
	tail -n 5000 "$LOGF" | awk -v ip="$ip" -v q="$q" -v mode="$mode" '
	$5 ~ /^query\[/ { n++; t[n] = $3; ty[n] = substr($5, 7, length($5) - 7); d[n] = $6; c[n] = $NF; st[n] = "ok"; last[$6] = n; next }
	$5 == "config" && / is (NXDOMAIN|NODATA)/ { k = last[$6]; if (k) st[k] = "blocked"; next }
	/ is (0\.0\.0\.0|::)$/ { dd = $(NF - 2); k = last[dd]; if (k) st[k] = "blocked"; next }
	$5 == "cached" { k = last[$6]; if (k && st[k] == "ok") st[k] = "cached"; next }
	END {
		m = 0
		for (i = n; i >= 1 && m < 300; i--) {
			if (ip != "" && c[i] != ip) continue
			if (q != "" && index(d[i], q) == 0) continue
			if (mode == "blocked" && st[i] != "blocked") continue
			if (mode == "allowed" && st[i] == "blocked") continue
			print t[i] "|" c[i] "|" ty[i] "|" d[i] "|" st[i]
			m++
		}
	}' > "$WEB/qlog.htm"
	gen_devices
	MSG="Log updated"
}

# ---------- 2.5: pause ----------
PAUSEF=/tmp/divui.paused
is_paused() {
	[ -f "$PAUSEF" ] || return 1
	u=$(cat "$PAUSEF" 2> /dev/null); now=$(date +%s)
	case "$u" in '' | *[!0-9]*) return 1 ;; esac
	[ "$u" -gt "$now" ]
}
pause_left() { if is_paused; then pu=$(tr -cd '0-9' < "$PAUSEF"); echo $((${pu:-0} - $(date +%s))); else echo 0; fi; }
# minutes until the next 07:00 on the router's clock
mins_to_morning() {
	h=$(date +%H); mi=$(date +%M); h=${h#0}; mi=${mi#0}
	m=$((7 * 60 - (${h:-0} * 60 + ${mi:-0})))
	[ "$m" -le 0 ] && m=$((m + 1440))
	echo "$m"
}
pause_label() { # minutes -> words
	if [ "$1" -lt 60 ]; then echo "$1 minutes"; elif [ "$1" = 60 ]; then echo "1 hour"; elif [ $(($1 % 60)) = 0 ]; then echo "$(($1 / 60)) hours"; else echo "$(($1 / 60)) h $(($1 % 60)) min"; fi
}
do_pause() {
	m=$(echo "$1" | tr -cd '0-9a-z')
	plab=""
	[ "$m" = morning ] && { m=$(mins_to_morning); plab="until 7:00 AM"; }
	case "$m" in
		0)
			rm -f "$PAUSEF"; restart_dns; MSG="Blocking is back on." ;;
		5 | 10 | 15 | 30 | 60 | 120 | 180 | 240 | 300 | 360 | 480 | 720 | 1440 | *)
			case "$m" in '' | *[!0-9]*) OK=false; MSG="Unknown pause length."; return ;; esac
			[ "$m" -ge 1 ] && [ "$m" -le 1440 ] || { OK=false; MSG="Pause can be 1 minute to 24 hours."; return; }
			[ -n "$plab" ] || plab="for $(pause_label "$m")"
			u=$(($(date +%s) + m * 60))
			echo "$u" > "$PAUSEF"
			restart_dns
			sh "$0" resume_at "$u" > /dev/null 2>&1 &
			sleep 2
			if grep -qE '^[[:space:]]*(conf-file|addn-hosts)=.*/diversion/' "$DNSCONF" 2> /dev/null; then
				MSG="Paused DivUI lists, but Diversion's own list is still loaded. Reinstall DivUI so its DNS hook runs last."
			else
				MSG="Blocking paused $plab. It turns back on by itself."
			fi ;;
		*) OK=false; MSG="Choose 5, 15, 30, 60 or 120 minutes." ;;
	esac
}
resume_at() { # epoch
	u=$1
	while :; do
		[ "$(cat "$PAUSEF" 2> /dev/null)" = "$u" ] || exit 0
		[ "$(date +%s)" -ge "$u" ] && break
		sleep 20
	done
	rm -f "$PAUSEF"
	restart_dns
	lock; detect; gen_status; unlock
}

# ---------- 2.5: schedules ----------
# schedules.txt: id|name|days(0-6 digits, 0=Sunday)|start HHMM|end HHMM|on 0/1|svc+svc+...
SCHF="$ADDON_DIR/schedules.txt"
sched_active() {
	[ -s "$SCHF" ] || return 0
	dow=$(date +%w); hm=$(date +%H%M); ydow=$(((dow + 6) % 7))
	awk -F'|' -v dow="$dow" -v ydow="$ydow" -v hm="$hm" '
	$6 == "1" {
		s = $4 + 0; e = $5 + 0; h = hm + 0; act = 0
		if (s < e) { if (index($3, dow) && h >= s && h < e) act = 1 }
		else if (s > e) { if ((index($3, dow) && h >= s) || (index($3, ydow) && h < e)) act = 1 }
		if (act) { n = split($7, a, "+"); for (i = 1; i <= n; i++) if (a[i] != "") print a[i] }
	}' "$SCHF" | sort -u
}
# one light 5-minute job does everything in the background (2.7)
sched_cron() {
	cru d divui_sched 2> /dev/null
	cru l 2> /dev/null | grep -q '#divui_tick#' || cru a divui_tick "*/5 * * * * $ADDON_DIR/divui.sh tick"
}
# the 5-minute job takes the lock for the part that changes DNS and the firewall, so it never runs at the same time as a command
tick_lock() {
	i=0
	while ! mkdir "$LOCK" 2> /dev/null; do
		lp=$(cat "$LOCK/pid" 2> /dev/null)
		if [ -n "$lp" ] && ! kill -0 "$lp" 2> /dev/null; then rm -rf "$LOCK"; continue; fi   # left behind by a run that ended
		i=$((i + 1)); [ "$i" -ge 25 ] && return 1; sleep 1
	done
	echo $$ > "$LOCK/pid"
}
do_tick() {
	job_running && return 0
	tick_lock || return 0
	# watchdog: DNS must answer (two tries, 5 s apart)
	if ! dns_ok; then
		sleep 5
		if ! dns_ok; then alert warn "DNS stopped answering. Restarting it."; restart_dns; fi
	fi
	# query logging asked for an hour: switch off when the hour is up
	if [ -f "$LOGON" ] && ! full_want; then rm -f "$LOGON"; [ "$(log_want_state)" != "$(log_state)" ] && restart_dns; fi
	count_tick
	# device profiles: restart an instance that stopped (its devices fall back to normal blocking until then)
	if [ -s "$DEVRF" ]; then prof_apply keep || { PFAIL=${PFAIL# }; alert warn "A device profile stopped and could not restart ($PFAIL). Those devices use normal blocking."; }; fi
	# a pause that ran out (its resume helper may have been stopped)
	if [ -f "$PAUSEF" ] && ! is_paused; then rm -f "$PAUSEF"; restart_dns; fi
	# bedtime starts/ends (and extra time running out)
	bed_apply
	# one-device pauses that ran out, focus time starting or ending
	dp_tick && prof_apply
	focus_apply
	# schedules
	[ -s "$SCHF" ] && sched_tick
	unlock
	hr=$(date +%H); today=$(date +%Y%m%d)
	# daily health check after 05:00
	if [ "$hr" -ge 5 ] && [ "$(cat "$DATA/.health_day" 2> /dev/null)" != "$today" ]; then
		echo "$today" > "$DATA/.health_day"
		log_rotate
		div_check > /dev/null 2>&1
		gen_report
		[ "$(date +%w)" = 0 ] && notify_report
		lock; OK=true; do_health > /dev/null 2>&1; unlock
		b=$(grep -c '^bad|' "$WEB/health.htm" 2> /dev/null); f=$(grep -c '^SELF|.*|0$' "$WEB/health.htm" 2> /dev/null)
		if [ "${b:-0}" -gt 0 ] || [ "${f:-0}" -gt 0 ]; then alert warn "Daily health check found ${b:-0} problem(s) and ${f:-0} self-test failure(s). See the Health tab."; fi
	fi
	# weekly backup to the USB drive after 05:00
	if [ "$hr" -ge 5 ] && [ -d /opt/share ]; then
		last=$(cat "$DATA/.backup_ts" 2> /dev/null); now=$(date +%s)
		case "$last" in '' | *[!0-9]*) last=0 ;; esac
		if [ $((now - last)) -ge 604800 ]; then echo "$now" > "$DATA/.backup_ts"; usb_backup auto > /dev/null 2>&1; fi
	fi
	gen_status_light
}
# status refresh without heavy work (used by the tick)
gen_status_light() { [ -f "$WEB/status.htm" ] || return 0; lock; gen_status; unlock; }
sched_tick() {
	[ -f "$SVC_FILE" ] || return 0
	cur=$(sched_active | tr '\n' ' ')
	[ "$cur" = "$(cat /tmp/divui.schlast 2> /dev/null)" ] && [ -s "$DATA/divui-services.conf" -o -z "$cur" ] && return 0
	echo "$cur" > /tmp/divui.schlast
	old=$(md5sum "$DATA/divui-services.conf" 2> /dev/null | cut -d' ' -f1)
	svc_build
	new=$(md5sum "$DATA/divui-services.conf" 2> /dev/null | cut -d' ' -f1)
	if [ "$old" != "$new" ]; then restart_dns; log "schedule change applied"; fi
	gen_services; gen_sched
}
sched_commit() {
	[ -f /tmp/divui.schnew ] || : > /tmp/divui.schnew
	{ tr -cd 'A-Za-z0-9_~+^-' < /tmp/divui.schnew | tr '^' '\n'; echo; } > /tmp/divui.sch
	: > "$SCHF.tmp"; n=0
	while IFS='~' read -r sid nm days st en on svcs; do
		[ -n "$sid" ] || continue
		case "$sid" in *[!a-z0-9]*) continue ;; esac
		days=$(echo "$days" | tr -cd '0-6'); [ -n "$days" ] || continue
		case "$st" in [0-2][0-9][0-5][0-9]) ;; *) continue ;; esac
		case "$en" in [0-2][0-9][0-5][0-9]) ;; *) continue ;; esac
		[ "$on" = 1 ] || on=0
		nm=$(echo "$nm" | cut -c1-40); [ -n "$nm" ] || nm="Schedule"
		svcs=$(echo "$svcs" | tr -cd 'a-z0-9_+')
		echo "$sid|$nm|$days|$st|$en|$on|$svcs" >> "$SCHF.tmp"; n=$((n + 1))
	done < /tmp/divui.sch
	mv -f "$SCHF.tmp" "$SCHF"
	rm -f /tmp/divui.schnew /tmp/divui.sch
	sched_cron
	old=$(md5sum "$DATA/divui-services.conf" 2> /dev/null | cut -d' ' -f1)
	svc_build
	new=$(md5sum "$DATA/divui-services.conf" 2> /dev/null | cut -d' ' -f1)
	[ "$old" != "$new" ] && restart_dns
	MSG="Saved $n schedule(s)."
}
gen_sched() {
	mkdir -p "$WEB"
	sched_active > /tmp/divui.act
	{
		printf '{"now":"%s","items":[' "$(date '+%a %H:%M')"
		[ -s "$SCHF" ] && awk -F'|' -v dow="$(date +%w)" -v hm="$(date +%H%M)" '
		BEGIN { ydow = (dow + 6) % 7 }
		{
			s = $4 + 0; e = $5 + 0; h = hm + 0; act = 0
			if ($6 == "1") {
				if (s < e) { if (index($3, dow) && h >= s && h < e) act = 1 }
				else if (s > e) { if ((index($3, dow) && h >= s) || (index($3, ydow) && h < e)) act = 1 }
			}
			if (NR > 1) printf ","
			printf "{\"id\":\"%s\",\"name\":\"%s\",\"days\":\"%s\",\"start\":\"%s\",\"end\":\"%s\",\"on\":%s,\"svcs\":\"%s\",\"active\":%s}", $1, $2, $3, $4, $5, ($6 == "1") ? "true" : "false", $7, act ? "true" : "false"
		}' "$SCHF"
		printf '],"active":['
		awk 'NR > 1 { printf "," } { printf "\"%s\"", $0 }' /tmp/divui.act
		printf ']}\n'
	} > "$WEB/sched.htm.tmp$$" && mv -f "$WEB/sched.htm.tmp$$" "$WEB/sched.htm"
	rm -f /tmp/divui.act
}

# ---------- 2.5: Safe Search ----------
SSF="$ADDON_DIR/safesearch.conf"
GDOMS="google.com google.ae google.com.sa google.com.qa google.com.kw google.com.bh google.com.om google.com.eg google.jo google.com.lb google.iq google.co.ma google.dz google.tn google.com.ly google.co.uk google.ca google.com.au google.co.nz google.ie google.de google.fr google.it google.es google.pt google.nl google.be google.ch google.at google.se google.no google.dk google.fi google.pl google.cz google.gr google.ro google.hu google.bg google.rs google.hr google.sk google.si google.lt google.lv google.ee google.lu google.is google.ru google.com.ua google.kz google.az google.ge google.am google.com.tr google.co.in google.com.pk google.com.bd google.lk google.com.np google.co.jp google.co.kr google.com.hk google.com.tw google.com.sg google.com.my google.co.id google.com.ph google.co.th google.com.vn google.co.za google.com.ng google.co.ke google.com.br google.com.mx google.com.ar google.cl google.com.co google.com.pe google.co.il"
ss_get() { grep -m1 "^$1=" "$SSF" 2> /dev/null | cut -d= -f2; }
ss_resolve() { # name -> "ipv4 ipv6" (first of each)
	srv=$(grep -m1 '^server=' /tmp/resolv.dnsmasq 2> /dev/null | cut -d= -f2 | cut -d'#' -f1)
	[ -n "$srv" ] || srv=1.1.1.1
	nslookup "$1" "$srv" 2> /dev/null | awk '/^Name:/ { f = 1; next } f && /^Address/ { sub(/^Address[ 0-9]*:[ \t]*/, ""); print $1 }' > /tmp/divui.ss
	v4=$(grep -m1 '^[0-9][0-9.]*$' /tmp/divui.ss); v6=$(grep -m1 ':' /tmp/divui.ss)
	rm -f /tmp/divui.ss
	echo "$v4 $v6"
}
ss_line() { # target "names..."
	r=$(ss_resolve "$1"); v4=$(echo "$r" | cut -d' ' -f1); v6=$(echo "$r" | cut -d' ' -f2)
	[ -n "$v4" ] || { SSFAIL="$SSFAIL $1"; return 0; }
	for n in $2; do
		if [ -n "$v6" ]; then echo "host-record=$n,$v4,$v6"; else echo "host-record=$n,$v4"; fi
	done
}
ss_build() {
	mkdir -p "$DATA"; SSFAIL=""
	g=$(ss_get google); y=$(ss_get youtube); b=$(ss_get bing); d=$(ss_get ddg)
	{
		if [ "$g" = 1 ]; then
			names=""; for x in $GDOMS; do names="$names $x www.$x"; done
			ss_line forcesafesearch.google.com "$names"
		fi
		yt="www.youtube.com m.youtube.com youtubei.googleapis.com youtube.googleapis.com www.youtube-nocookie.com"
		[ "$y" = 1 ] && ss_line restrictmoderate.youtube.com "$yt"
		[ "$y" = 2 ] && ss_line restrict.youtube.com "$yt"
		[ "$b" = 1 ] && ss_line strict.bing.com "www.bing.com bing.com"
		[ "$d" = 1 ] && ss_line safe.duckduckgo.com "duckduckgo.com www.duckduckgo.com start.duckduckgo.com html.duckduckgo.com"
	} > "$DATA/divui-safesearch.conf.tmp"
	if [ -n "$SSFAIL" ] && [ -s "$DATA/divui-safesearch.conf" ]; then
		rm -f "$DATA/divui-safesearch.conf.tmp"; return 1
	fi
	mv -f "$DATA/divui-safesearch.conf.tmp" "$DATA/divui-safesearch.conf"
	[ -z "$SSFAIL" ]
}
do_ss() { # "g,y,b,d"
	[ -d /opt/share ] || { OK=false; MSG="The USB drive (/opt) is not mounted."; return; }
	g=$(echo "$1" | cut -d, -f1 | tr -cd '01'); y=$(echo "$1" | cut -d, -f2 | tr -cd '012'); b=$(echo "$1" | cut -d, -f3 | tr -cd '01'); d=$(echo "$1" | cut -d, -f4 | tr -cd '01')
	printf 'google=%s\nyoutube=%s\nbing=%s\nddg=%s\n' "${g:-0}" "${y:-0}" "${b:-0}" "${d:-0}" > "$SSF"
	if ss_build; then MSG="Safe Search saved."; else OK=false; MSG="Saved, but could not look up:$SSFAIL. Check the internet connection and save again."; fi
	restart_dns
}

# ---------- 2.5: backup & restore ----------
backup_content() {
	{
		echo "#DIVUI-BACKUP 1 $VERSION $(date '+%Y-%m-%d %H:%M')"
		echo "[allow]"; list_domains "$ALLOW"
		echo "[deny]"; list_domains "$DENY"
		echo "[lists]"; cat "$ENABLED" 2> /dev/null
		echo "[custom]"; cat "$CUSTOM" 2> /dev/null
		echo "[services]"; cat "$SVC_ON" 2> /dev/null
		echo "[schedules]"; cat "$SCHF" 2> /dev/null
		echo "[safesearch]"; cat "$SSF" 2> /dev/null
		echo "[settings]"; echo "update=$(cat "$SCHED" 2> /dev/null)"
		echo "[devices]"; cat "$DEVRF" 2> /dev/null
		echo "[people]"; cat "$PEOPLEF" 2> /dev/null
		echo "[names]"; cat "$NAMESF" 2> /dev/null
		echo "[strict]"; cat "$STRICTF" 2> /dev/null
		echo "[bedtime]"; cat "$BEDF" 2> /dev/null
		echo "[focus]"; cat "$FOCUSF" 2> /dev/null
		echo "[focuscats]"; cat "$FOCUSC" 2> /dev/null
		echo "[end]"
	}
}
do_backup() { mkdir -p "$WEB"; backup_content > "$WEB/backup.htm"; MSG="Backup ready"; }
BKD="$DATA/backups"
usb_backup() { # auto|manual
	[ -d /opt/share ] || { OK=false; MSG="The USB drive (/opt) is not mounted."; return; }
	mkdir -p "$BKD"
	f="$BKD/divui-backup-$(date +%Y%m%d-%H%M).txt"
	backup_content > "$f"
	ls -1 "$BKD"/divui-backup-*.txt 2> /dev/null | sort -r | awk 'NR > 4' | while read -r old; do rm -f "$old"; done
	echo "$(date +%s)" > "$DATA/.backup_ts"
	gen_backups
	MSG="Saved ${f##*/} on the USB drive (keeps the last 4)."
}
gen_backups() {
	mkdir -p "$WEB"
	ls -1 "$BKD"/divui-backup-*.txt 2> /dev/null | sort -r | while read -r f; do
		echo "${f##*/}|$(wc -c < "$f" | tr -d ' ')"
	done > "$WEB/backups.htm"
}
bk_name_ok() { echo "$1" | grep -qE '^divui-backup-[0-9]{8}-[0-9]{4}\.txt$' && [ -f "$BKD/$1" ]; }
backup_get() { if bk_name_ok "$1"; then cp -f "$BKD/$1" "$WEB/backup.htm"; MSG="Backup ready"; else OK=false; MSG="Backup not found."; fi; }
restore_local() { if bk_name_ok "$1"; then tr -d '\r' < "$BKD/$1" > /tmp/divui.rst; restore_apply; else OK=false; MSG="Backup not found."; fi; }
restore_finish() { # raw|gz  length
	want=$2; have=$(wc -c < /tmp/divui.up 2> /dev/null | tr -d ' ')
	if [ "$have" != "$want" ]; then OK=false; MSG="Upload incomplete. Please try again."; return; fi
	if echo "YQ==" | base64 -d 2> /dev/null | grep -q a; then dec="base64 -d"; else dec="openssl base64 -d -A"; fi
	$dec < /tmp/divui.up > /tmp/divui.rst 2> /dev/null; rm -f /tmp/divui.up
	tr -d '\r' < /tmp/divui.rst > /tmp/divui.rst2; mv -f /tmp/divui.rst2 /tmp/divui.rst
	restore_apply
}
restore_apply() { # applies /tmp/divui.rst
	if ! head -n 1 /tmp/divui.rst | grep -q '^#DIVUI-BACKUP 1 ' || ! grep -q '^\[end\]$' /tmp/divui.rst; then
		rm -f /tmp/divui.rst; OK=false; MSG="That is not a complete DivUI backup file. Nothing was changed."; return
	fi
	rm -f /tmp/divui.r.*
	awk '/^\[[a-z]+\]$/ { sec = substr($0, 2, length($0) - 2); next } sec != "" && sec != "end" { f = "/tmp/divui.r." sec; print > f }' /tmp/divui.rst
	rm -f /tmp/divui.rst
	touch "$ENABLED"
	# custom lists first, so their ids are known
	if [ -f /tmp/divui.r.custom ]; then grep -E '^c[0-9]+\|(exact|wild)\|(block|allow)\|' /tmp/divui.r.custom > "$CUSTOM"; fi
	if [ -f /tmp/divui.r.lists ]; then
		cat "$CATALOG" "$CUSTOM" 2> /dev/null | cut -d'|' -f1 > /tmp/divui.ids
		grep -xFf /tmp/divui.ids /tmp/divui.r.lists | sort -u > "$ENABLED"
	fi
	if [ -f /tmp/divui.r.services ] && [ -f "$SVC_FILE" ]; then
		cut -d'|' -f1 "$SVC_FILE" > /tmp/divui.ids
		grep -xFf /tmp/divui.ids /tmp/divui.r.services | sort -u > "$SVC_ON"
	fi
	if [ -f /tmp/divui.r.schedules ]; then grep -E '^[a-z0-9]+\|[A-Za-z0-9_ -]*\|[0-6]+\|[0-9]{4}\|[0-9]{4}\|[01]\|[a-z0-9_+]*$' /tmp/divui.r.schedules > "$SCHF"; fi
	if [ -f /tmp/divui.r.safesearch ]; then grep -E '^(google|youtube|bing|ddg)=[012]$' /tmp/divui.r.safesearch > "$SSF"; fi
	if [ -f /tmp/divui.r.settings ]; then
		u=$(grep -m1 '^update=' /tmp/divui.r.settings | cut -d= -f2)
		case "$u" in daily | weekly | off) echo "$u" > "$SCHED" ;; esac
	fi
	if [ -f /tmp/divui.r.devices ]; then grep -E '^([0-9A-F]{2}:){5}[0-9A-F]{2}\|(strict|open|normal)\|[0-9]*$' /tmp/divui.r.devices > "$DEVRF"; [ -s "$DEVRF" ] || rm -f "$DEVRF"; fi
	if [ -f /tmp/divui.r.names ]; then grep -E '^([0-9A-F]{2}:){5}[0-9A-F]{2}\|[A-Za-z0-9%._~-]+$' /tmp/divui.r.names > "$NAMESF"; [ -s "$NAMESF" ] || rm -f "$NAMESF"; fi
	if [ -f /tmp/divui.r.people ]; then grep -E '^[0-9]+\|[A-Za-z0-9%._~-]+\|(strict|open|normal)$' /tmp/divui.r.people > "$PEOPLEF"; [ -s "$PEOPLEF" ] || rm -f "$PEOPLEF"; fi
	if [ -f /tmp/divui.r.focus ]; then grep -E '^[0-9]+\|[0-6]*\|[0-9]{4}\|[0-9]{4}\|[01]$' /tmp/divui.r.focus > "$FOCUSF"; [ -s "$FOCUSF" ] || rm -f "$FOCUSF"; fi
	if [ -f /tmp/divui.r.focuscats ]; then grep -E '^cats=[0-9.]*$' /tmp/divui.r.focuscats > "$FOCUSC"; fi
	if [ -f /tmp/divui.r.bedtime ]; then grep -E '^[0-9]+\|[0-6]*\|[0-9]{4}\|[0-9]{4}\|[01]$' /tmp/divui.r.bedtime > "$BEDF"; [ -s "$BEDF" ] || rm -f "$BEDF"; fi
	if [ -f /tmp/divui.r.strict ]; then grep -E '^(cats=[0-9.]*|ss=[01])$' /tmp/divui.r.strict > "$STRICTF"; fi
	na=0; nd=0
	for k in allow deny; do
		f=/tmp/divui.r.$k
		[ -s "$f" ] || continue
		ITEMS=$(grep -E '^[a-z0-9._-]+$' "$f" | tr '\n' ',')
		[ -n "$ITEMS" ] || continue
		OP=add; LST=$k; do_edit
		[ "$k" = allow ] && na=$N; [ "$k" = deny ] && nd=$N
	done
	rm -f /tmp/divui.r.* /tmp/divui.ids
	OK=true
	svc_build; ss_build; apply_schedule; sched_cron
	prof_apply > /dev/null 2>&1
	need=""
	for id in $(enabled_ids); do [ -s "$DATA/src/$id.txt" ] || need="$need $id"; done
	start_job "$need"
	MSG="Restored: $na allowlist and $nd denylist entries added, $(wc -l < "$ENABLED" | tr -d ' ') block lists, $(wc -l < "$SVC_ON" 2> /dev/null | tr -d ' ') services. Block lists are updating in the background."
}

# ---------- 2.5: health check + self-test ----------
hc() { echo "$1|$2|$3" >> "$WEB/health.tmp"; }
selftest() { # name expected command...
	nm=$1; exp=$2; shift 2
	got=$("$@" 2> /dev/null | head -n 1)
	if [ "$got" = "$exp" ]; then echo "SELF|$nm|1"; else echo "SELF|$nm|0"; fi
}
st_awk_concat() { echo "a b" | awk '{ x = "q"; if (x != "") x = x ","; x = x $2; print x }'; }
st_awk_funcs() { echo "A.B" | awk '{ n = split(tolower($0), p, "."); print n p[2] index($0, "B") substr($0, 1, 1) length($0) }'; }
st_awk_files() { printf 'x\n' > /tmp/divui.t1; printf 'y\n' > /tmp/divui.t2; awk 'FILENAME == ARGV[1] { a = $0; next } { print a $0 }' /tmp/divui.t1 /tmp/divui.t2; }
st_awk_nrfnr() { printf 'b\n' > /tmp/divui.t1; printf 'a\nb\n' > /tmp/divui.t2; awk 'NR == FNR { k[$0] = 1; next } !($0 in k)' /tmp/divui.t1 /tmp/divui.t2; }
st_grep_f() { printf 'a\nb\n' > /tmp/divui.t1; printf 'b\n' > /tmp/divui.t2; grep -vxFf /tmp/divui.t2 /tmp/divui.t1; }
st_sed_r() { echo "ab12" | sed -r 's/[0-9]+$//'; }
st_date_r() { printf 'x' > /tmp/divui.t1; date -r /tmp/divui.t1 '+%Y' > /dev/null 2>&1 && echo ok; }
st_readlink() { readlink -f /proc/self > /dev/null 2>&1 && echo ok; }
st_tailc() { printf 'xy' | tail -c 1; }
st_headc() { printf 'xy' | head -c 1; }
st_gzip() { printf 'x' | gzip -c > /tmp/divui.t1.gz 2> /dev/null && gunzip -t /tmp/divui.t1.gz 2> /dev/null && echo ok; }
st_b64() { if echo "YQ==" | base64 -d 2> /dev/null | grep -q a; then echo ok; elif echo "YQ==" | openssl base64 -d -A 2> /dev/null | grep -q a; then echo ok; fi; }
st_md5() { printf 'x' | md5sum | cut -c1-6; }
st_sortu() { printf 'b\na\nb\n' | sort -u | tr '\n' ' '; }
st_curl() { find_curl; [ -n "$CURLS" ] && echo ok; }
st_cru() { cru l > /dev/null 2>&1 && echo ok; }
st_crond() { pidof crond > /dev/null 2>&1 && echo ok; }
do_health() {
	mkdir -p "$WEB"; : > "$WEB/health.tmp"
	lan=$(nvram get lan_ipaddr 2> /dev/null)
	srvs=$(grep '^server=' /tmp/resolv.dnsmasq 2> /dev/null | cut -d= -f2 | tr '\n' ' ')
	loop=""
	for s0 in $srvs; do s=${s0%%#*}; [ "$s" = "$lan" ] && loop=1; case "$s" in 127.*) loop=1 ;; esac; done
	if [ -z "$srvs" ]; then hc warn "Upstream DNS" "No upstream DNS servers found in /tmp/resolv.dnsmasq."
	elif [ -n "$loop" ]; then hc bad "Upstream DNS" "The router is set to ask itself ($lan) for DNS, which slows every lookup. Set WAN DNS to 1.1.1.1 and 1.0.0.1. Now: $srvs"
	else hc ok "Upstream DNS" "Using $srvs"
	fi
	find_curl; c=""; for x in $CURLS; do c=$x; break; done
	if [ -n "$c" ]; then
		worst=0; out=""
		for dm in example.com wikipedia.org github.com; do
			t=$("$c" -o /dev/null -s -m 6 -w '%{time_namelookup}' "https://$dm" 2> /dev/null); rc=$?
			ms=$(echo "$t" | awk '{ printf "%d", $1 * 1000 }')
			[ -n "$ms" ] || ms=0
			# curl reports 0 when the lookup itself failed
			if [ "$rc" != 0 ] && [ "$ms" = 0 ]; then out="$out $dm failed"; worst=9999; continue; fi
			out="$out $dm ${ms}ms"; [ "$ms" -gt "$worst" ] && worst=$ms
		done
		if [ "$worst" -le 100 ]; then hc ok "DNS speed" "$out"
		elif [ "$worst" -le 500 ]; then hc warn "DNS speed" "Slower than ideal:$out"
		elif echo "$out" | grep -q failed; then hc bad "DNS speed" "Some lookups failed (no internet, or DNS not answering):$out"
		else hc bad "DNS speed" "Slow lookups:$out"
		fi
	else hc warn "DNS speed" "curl is not installed, so speed could not be measured (opkg install curl ca-bundle)."
	fi
	if main_running; then hc ok "DNS service" "dnsmasq is running"; else hc bad "DNS service" "dnsmasq is not running"; fi
	if is_paused; then hc warn "Ad blocking" "Paused for $(($(pause_left) / 60 + 1)) more minute(s)."
	elif [ -n "$(active_hosts)" ] || div6_active; then hc ok "Ad blocking" "Diversion is active"
	else hc bad "Ad blocking" "Diversion's list is not loaded in dnsmasq."
	fi
	mem=$(awk '/^MemFree:|^Buffers:|^Cached:/ { s += $2 } END { printf "%d", s / 1024 }' /proc/meminfo)
	tot=$(awk '/^MemTotal:/ { printf "%d", $2 / 1024 }' /proc/meminfo)
	if [ "$mem" -lt 15 ]; then hc bad "Memory" "Only ${mem} MB of ${tot} MB free."
	elif [ "$mem" -lt 40 ]; then hc warn "Memory" "${mem} MB of ${tot} MB free. Consider fewer block lists."
	else hc ok "Memory" "${mem} MB of ${tot} MB free"
	fi
	sw=$(awk 'NR > 1 { s += $3 } END { printf "%d", s / 1024 }' /proc/swaps 2> /dev/null)
	if [ "${sw:-0}" -gt 0 ]; then hc ok "Swap" "${sw} MB swap on the USB drive"; else hc warn "Swap" "No swap file. Big block-list updates can run out of memory. Use Create swap file in the Health tab."; fi
	lsz=$(log_size "$LOGF"); lmb=$((${lsz:-0} / 1048576))
	case "$(log_state)" in full) lst="on (full log)" ;; count) lst="counting only (in memory)" ;; *) lst="off" ;; esac
	if [ "$lmb" -gt 50 ]; then hc warn "Query log" "${lmb} MB, logging is $lst. DivUI trims it above 20 MB each morning."; else hc ok "Query log" "${lmb} MB, logging is $lst"; fi
	jf=$(df -k /jffs 2> /dev/null | tail -n 1 | awk '{ v = $(NF - 1); sub(/%/, "", v); printf "%d", v }')
	if [ "${jf:-0}" -gt 85 ]; then hc warn "JFFS space" "${jf}% used. Settings may fail to save."; else hc ok "JFFS space" "${jf:-0}% used"; fi
	if [ -d /opt/share ]; then
		fr=$(df -k /opt 2> /dev/null | awk 'NR > 1 { v = $(NF - 2) } END { printf "%d", v / 1024 }')
		if [ "${fr:-0}" -lt 100 ]; then hc warn "USB drive" "Only ${fr} MB free on the USB drive."; else hc ok "USB drive" "${fr} MB free"; fi
	else hc bad "USB drive" "The USB drive (/opt) is not mounted."
	fi
	ld=$(cut -d' ' -f1 /proc/loadavg)
	if echo "$ld" | awk '{ exit !($1 > 2) }'; then hc warn "CPU load" "Load is $ld (busy)."; else hc ok "CPU load" "Load $ld"; fi
	dv=0; [ -n "$BL_CONF" ] && dv=$(grep -c '^server=/[^#]*/$' "$BL_CONF" 2> /dev/null)
	ex=$(cut -d'|' -f1 "$DATA/totals" 2> /dev/null); wl=$(cut -d'|' -f2 "$DATA/totals" 2> /dev/null)
	sv=0; [ -f "$DATA/divui-services.conf" ] && sv=$(wc -l < "$DATA/divui-services.conf" | tr -d ' ')
	hc ok "Rules loaded" "Diversion ${dv:-0}, DivUI lists $((${ex:-0} + ${wl:-0})), services ${sv:-0}. Total $((${dv:-0} + ${ex:-0} + ${wl:-0} + ${sv:-0}))"
	dm=$(dns_mem)
	if [ -n "$dm" ]; then
		if [ "$dm" -gt 90 ]; then hc warn "DNS server memory" "dnsmasq uses ${dm} MB. Consider fewer block lists."; else hc ok "DNS server memory" "dnsmasq uses ${dm} MB"; fi
	fi
	if [ -f "$DATA/lean" ]; then
		IFS='|' read -r re rw ke kw ld ls < "$DATA/lean"
		if lean_on; then hc ok "Lean mode" "Skipped $((${ld:-0} + ${ls:-0})) duplicate rules ($ld already blocked by Diversion, $ls under a broader DivUI rule). DivUI rules: $((${re:-0} + ${rw:-0})) before, $((${ke:-0} + ${kw:-0})) after."
		else hc warn "Lean mode" "Off. Turning it on in Block lists skips rules that have no effect and saves memory."; fi
	fi
	if is_enabled hz_doh || is_enabled hz_bypass; then hc ok "Encrypted DNS bypass" "DoH servers are blocked"
	else hc warn "Encrypted DNS bypass" "Phones and browsers with 'secure DNS' can skip your blocking. Turn on 'Encrypted DNS (DoH) servers' in Block lists."
	fi
	if dnsf_on; then hc ok "DNS Filter" "Router forces devices to use its DNS"
	else hc warn "DNS Filter" "Devices set to their own DNS (like 8.8.8.8) skip the blocker. Turn on 'Every device uses the router's DNS' in the Devices tab."
	fi
	if [ "$(fd_get dot)" = 1 ]; then hc ok "Encrypted DNS (DoT)" "Blocked on port 853"; fi
	if [ -s "$BEDF" ]; then bn=$(bed_active_pids | wc -l | tr -d ' '); hc ok "Bedtime" "Set for $(grep -c '|1$' "$BEDF") person(s); $bn in bedtime now"; fi
	for pf in strict open; do
		prof_used "$pf" || continue
		if prof_running "$pf"; then hc ok "$(pf_name "$pf") profile" "Running ($(grep -c "|$pf|" "$DEVRF") device(s), $(cnt . "$PEOPLEF") people)"
		else hc bad "$(pf_name "$pf") profile" "Not running, so its devices use normal blocking. Save the Devices tab to try again."; fi
	done
	v6=$(nvram get ipv6_service 2> /dev/null)
	if [ -n "$v6" ] && [ "$v6" != "disabled" ]; then hc warn "IPv6" "IPv6 is on ($v6). Make sure IPv6 DNS points to the router, or devices may use your ISP's IPv6 DNS and skip blocking."
	else hc ok "IPv6" "Off, so no IPv6 DNS bypass"
	fi
	yr=$(date +%Y)
	if [ "$yr" -ge 2025 ]; then hc ok "Router clock" "$(date '+%Y-%m-%d %H:%M') (schedules use this)"; else hc bad "Router clock" "The clock is not set, so schedules will not work."; fi
	cst=$(dns_cache_stats)
	if [ -n "$cst" ]; then
		set -- $cst; csz=$1; cru=$2; cfw=$3; clo=$4
		used=${cru%/*}; ins=${cru#*/}
		hit=$(awk -v f="${cfw:-0}" -v l="${clo:-0}" 'BEGIN { t = f + l; if (t > 0) printf "%d", l * 100 / t; else printf "0" }')
		if [ "${used:-0}" -gt 0 ] && [ "$csz" -lt 10000 ]; then
			hc warn "DNS cache" "$csz entries, ${hit}% of lookups answered from memory. The cache is full and dropping entries ($used so far); a bigger cache would help."
		else
			hc ok "DNS cache" "$csz entries, ${hit}% of lookups answered from memory${ins:+, $ins entries stored since the last restart}"
		fi
	else
		cn=$(dns_cache_now); [ -n "$cn" ] && hc ok "DNS cache" "$cn entries"
	fi
	pb=$(cat "$PROBEF" 2> /dev/null)
	if [ "$pb" = none ]; then hc warn "DNS safety check" "The router did not answer any local test name, so DivUI only checks that dnsmasq is running after changes."
	elif [ -n "$pb" ]; then hc ok "DNS safety check" "Changes are verified by looking up '$pb'. Last working setup saved: $(cat "$GOOD/.when" 2> /dev/null || echo not yet)"
	fi
	if [ -f "$SAFEF" ]; then hc bad "Safe mode" "DivUI's rules are switched off because DNS failed with them on. Use 'Try again' on the Dashboard."; fi
	{
		selftest "awk append" "q,b" st_awk_concat
		selftest "awk split/index/substr" "2b3A3" st_awk_funcs
		selftest "awk multi-file" "xy" st_awk_files
		selftest "awk compare files" "a" st_awk_nrfnr
		selftest "grep pattern files" "a" st_grep_f
		selftest "sed -r" "ab" st_sed_r
		selftest "date -r" "ok" st_date_r
		selftest "readlink -f" "ok" st_readlink
		selftest "tail -c" "y" st_tailc
		selftest "head -c" "x" st_headc
		selftest "gzip check" "ok" st_gzip
		selftest "base64 decode" "ok" st_b64
		selftest "md5sum" "9dd4e4" st_md5
		selftest "sort -u" "a b " st_sortu
		selftest "curl" "ok" st_curl
		selftest "cron (cru)" "ok" st_cru
		selftest "cron service" "ok" st_crond
	} >> "$WEB/health.tmp"
	rm -f /tmp/divui.t1 /tmp/divui.t2 /tmp/divui.t1.gz
	echo "TIME|$(date '+%Y-%m-%d %H:%M:%S')|" >> "$WEB/health.tmp"
	mv -f "$WEB/health.tmp" "$WEB/health.htm"
	bad=$(grep -c '^bad|' "$WEB/health.htm"); wn=$(grep -c '^warn|' "$WEB/health.htm"); sf=$(grep -c '^SELF|.*|0$' "$WEB/health.htm")
	MSG="Health check: $bad problem(s), $wn warning(s), $sf self-test failure(s)."
}

# ---------- self-update from the web page ----------
up_finish() { # gz|raw  expected-length
	kind=$1; want=$2
	have=$(wc -c < /tmp/divui.up 2> /dev/null | tr -d ' ')
	if [ "$have" != "$want" ]; then OK=false; MSG="Upload incomplete ($have of $want). Please try again."; return; fi
	f=/tmp/divui-update.sh
	if echo "YQ==" | base64 -d 2> /dev/null | grep -q a; then dec="base64 -d"; else dec="openssl base64 -d -A"; fi
	if [ "$kind" = gz ]; then
		$dec < /tmp/divui.up > "$f.gz" 2> /dev/null
		if ! gunzip -t "$f.gz" 2> /dev/null; then rm -f "$f.gz" /tmp/divui.up; OK=false; MSG="The update text is incomplete or damaged (checksum failed). Copy it again in full. Nothing was changed."; return; fi
		gunzip -c "$f.gz" > "$f"; rm -f "$f.gz"
	else $dec < /tmp/divui.up > "$f" 2> /dev/null
	fi
	rm -f /tmp/divui.up
	install_file "$f"
}
install_file() { # checks an installer and runs it in the background
	f=$1
	if ! head -n 1 "$f" | grep -q '^#!/bin/sh' || ! grep -q 'DIVUI-PAGE-MARKER' "$f" || ! grep -q 'DIVUI_SH_EOF' "$f" || ! tail -n 1 "$f" | grep -q 'divui.sh" install$'; then
		rm -f "$f"; OK=false; MSG="That is not a DivUI installer, or it was damaged. Nothing was changed."; return
	fi
	if ! sh -n "$f" 2> /dev/null; then rm -f "$f"; OK=false; MSG="The installer has errors. Nothing was changed."; return; fi
	newv=$(grep -m1 -oE '^VERSION="[0-9.]+"' "$f" | grep -oE '[0-9.]+')
	( sleep 2; DIVUI_AUTO=1 sh "$f" -y < /dev/null > /tmp/divui-update.log 2>&1; rm -f "$f" ) > /dev/null 2>&1 &
	MSG="Installing DivUI ${newv:-update}. The page will reload in a few seconds."
}

# ---------- 4.3: updates straight from GitHub ----------
GH_RAW="https://raw.githubusercontent.com/DivTeam2/DivUI/main"
GHF="$DATA/ghcheck"           # latest|checked epoch|note
do_ghcheck() {
	mkdir -p "$DATA"; now=$(date +%s)
	ET=""; REF=""; if ! fetch "$GH_RAW/version.txt?t=$now" /tmp/divui.ghv; then
		echo "|$now|$FERR" > "$GHF"; OK=false; MSG="Could not reach GitHub: $FERR"; return
	fi
	v=$(grep -m1 -oE '^[0-9]+(\.[0-9]+)*' /tmp/divui.ghv); rm -f /tmp/divui.ghv
	[ -n "$v" ] || { echo "|$now|GitHub did not send a version number." > "$GHF"; OK=false; MSG="GitHub did not send a version number."; return; }
	echo "$v|$now|" > "$GHF"
	if [ "$(ver_gt "$v" "$VERSION")" = 1 ]; then MSG="DivUI $v is available (you have $VERSION)."; else MSG="You have the newest DivUI ($VERSION)."; fi
}
do_ghupdate() {
	f=/tmp/divui-update.sh
	ET=""; REF=""; if ! fetch "$GH_RAW/divui-install.sh?t=$(date +%s)" "$f"; then rm -f "$f"; OK=false; MSG="Could not download the update from GitHub: $FERR. Nothing was changed."; return; fi
	install_file "$f"
}

# ---------- status ----------
gen_status() {
	( gen_status_real ) && return 0
	log "could not build the status file"
	req=$(cat "$REQ" 2> /dev/null); [ -n "$req" ] || req='{"id":"0","ok":false,"msg":""}'
	mkdir -p "$WEB"
	printf '{"broken":true,"addon":"%s","req":%s}\n' "$VERSION" "$req" > "$WEB/status.htm"
	return 1
}
gen_status_real() {
	mkdir -p "$WEB"
	inst=false; [ -d "$DIV_DIR" ] && inst=true
	act=false; { [ -n "$(active_hosts)" ] || div6_active; } && act=true
	run=false; main_running && run=true
	files=""; cnt=0; upd=""
	for h in $(active_hosts); do
		[ -f "$h" ] || continue
		files="$files\"$(json_str "$h")\","
		c=$(awk '!/^[[:space:]]*#/ && NF >= 2 { n += NF - 1 } END { print n + 0 }' "$h")
		cnt=$((cnt + c))
		[ -z "$upd" ] && upd=$(date -r "$h" '+%Y-%m-%d %H:%M' 2>/dev/null)
	done
	if [ -n "$DIV6" ]; then
		for h in $(div_confs); do
			[ -f "$h" ] || continue
			files="$files\"$(json_str "$h")\","
			case "$h" in *allowlist*) ;; *) c=$(grep -c '^server=/[^#]*/$' "$h" 2> /dev/null); cnt=$((cnt + ${c:-0})) ;; esac
		done
		[ -f "$BL_CONF" ] && upd=$(date -r "$BL_CONF" '+%Y-%m-%d %H:%M' 2> /dev/null)
	fi
	files=${files%,}
	rb=false; [ -n "$(rebuild_cmd)" ] && rb=true
	lg=false; [ -f "$LOGF" ] && lg=true
	lists=""
	for k in allow deny wc; do
		f=$(list_path "$k")
		if [ -n "$f" ] && [ -f "$f" ]; then
			list_domains "$f" > "$WEB/$k.htm"
			n=$(wc -l < "$WEB/$k.htm" | tr -d ' ')
			fmt=plain; [ -n "$(list_prefix "$f")" ] && fmt=hosts
			lists="$lists\"$k\":{\"path\":\"$(json_str "$f")\",\"count\":$n,\"format\":\"$fmt\"},"
		else
			: > "$WEB/$k.htm"
			lists="$lists\"$k\":{\"path\":\"\",\"count\":0,\"format\":\"\"},"
		fi
	done
	lists=${lists%,}
	req=$(cat "$REQ" 2>/dev/null); [ -n "$req" ] || req='{"id":"0","ok":true,"msg":"","n":0,"skip":0,"bad":0}'
	{
		printf '{"addon":"%s","time":"%s",' "$VERSION" "$(date '+%Y-%m-%d %H:%M:%S')"
		printf '"div":{"installed":%s,"active":%s,"version":"%s","dir":"%s","rules":%s},' "$inst" "$act" "$(json_str "$(div_version)")" "$(json_str "$DIV_DIR")" "$([ -n "$DIV6" ] && echo true || echo false)"
		printf '"dns":{"running":%s,"deny_active":%s},' "$run" "$(deny_is_active && echo true || echo false)"
		printf '"blocking":{"files":[%s],"count":%s,"updated":"%s"},' "$files" "$cnt" "$upd"
		printf '"paused":%s,"ss":"%s","sched_active":%s,' "$(pause_left)" "$(ss_get google)$(ss_get youtube)$(ss_get bing)$(ss_get ddg)" "$(sched_active | wc -l | tr -d ' ')"
		printf '"alerts":%s,"safemode":%s,"last_backup":"%s","health_bad":%s,"probe":"%s",' "$(cnt . "$DATA/alerts")" "$([ -f "$SAFEF" ] && echo true || echo false)" "$(ls -1 "$DATA/backups" 2> /dev/null | sort -r | head -n 1 | sed 's/divui-backup-//; s/.txt//')" "$(cnt '^bad|' "$WEB/health.htm")" "$(cat "$PROBEF" 2> /dev/null)"
		printf '"cache_now":"%s","cache_set":"%s",' "$(dns_cache_now)" "$(cat "$CACHEF" 2> /dev/null)"
		ls_left=$(($(log_until) - $(date +%s))); [ "$ls_left" -lt 0 ] && ls_left=0
		printf '"log_mode":"%s","log_state":"%s","log_on":%s,"log_left":%s,"log_mb":%s,"counts":%s,' "$(log_mode)" "$(log_state)" "$(log_active && echo true || echo false)" "$ls_left" "$(($(log_size "$LOGF") / 1048576))" "$(counts_json)"
		printf '"fdns":"%s","fdns_on":%s,"swap_mb":%s,"swap_job":%s,' "$(fd_get dns)$(fd_get dot)" "$(dnsf_active && echo true || echo false)" "$(swap_mb)" "$(swap_running && echo true || echo false)"
		printf '"dv":%s,' "$(dv_json)"
		printf '"dpause":"%s","focus_now":"%s","notify":"%s%s","mail_ready":%s,' "$(dp_list | tr ' ' '@' | tr '\n' ' ' | sed 's/ *$//')" "$(focus_active_pids | tr ' ' '@' | tr '\n' ' ' | sed 's/ *$//')" "$(nt_get on)" "$(nt_get boot)" "$(mail_ready && echo true || echo false)"
		printf '"pause_until":%s,' "$(is_paused && cat "$PAUSEF" || echo 0)"
		printf '"bed_now":"%s","bed_x":"%s","koff":"%s","gh":"%s",' "$(bed_now_json)" "$(bed_x_json)" "$(koff_list | tr ' ' '@' | tr '\n' ' ' | sed 's/ *$//')" "$(head -n 1 "$GHF" 2> /dev/null | tr -d '"\\')"
		printf '"divcheck":"%s","divup":%s,' "$(json_str "$(cat "$DVCHK" 2> /dev/null)")" "$(dv_running && echo true || echo false)"
		printf '"strict":"%s","prof":"%s%s",' "$(st_get cats)|$(st_get ss)" "$(prof_running strict && echo s)" "$(prof_running open && echo o)$(prof_running focus && echo f)"
		printf '"lean":"%s","lean_on":%s,"dns_mb":"%s",' "$(cat "$DATA/lean" 2> /dev/null)" "$(lean_on && echo true || echo false)" "$(dns_mem)"
		printf '"svc":%s,' "$( [ -f "$SVC_ON" ] && wc -l < "$SVC_ON" | tr -d ' ' || echo 0)"
		printf '"extra":{"exact":%s,"wild":%s},' "$(cut -d'|' -f1 "$DATA/totals" 2>/dev/null || echo 0)" "$(cut -d'|' -f2 "$DATA/totals" 2>/dev/null || echo 0)"
		printf '"lists":{%s},"rebuild":%s,"log":%s,"req":%s}\n' "$lists" "$rb" "$lg" "$req"
	} > "$WEB/status.htm.tmp$$" && mv -f "$WEB/status.htm.tmp$$" "$WEB/status.htm"
	if [ -f "$DATA/alerts" ]; then cp -f "$DATA/alerts" "$WEB/alerts.htm"; else : > "$WEB/alerts.htm"; fi
}

process_cmd() {
	CMD=$(am_settings_get divui_cmd)
	[ -n "$CMD" ] || return 0
	ID=$(printf '%s' "$CMD" | cut -d';' -f1)
	OP=$(printf '%s' "$CMD" | cut -d';' -f2)
	LST=$(printf '%s' "$CMD" | cut -d';' -f3)
	ITEMS=$(printf '%s' "$CMD" | cut -d';' -f4-)
	case "$ID" in '' | *[!0-9]*) return 0 ;; esac
	[ "$ID" = "$(cat /tmp/divui.lastid 2>/dev/null)" ] && return 0
	echo "$ID" > /tmp/divui.lastid
	# upload pieces: just store them and answer at once (no status rebuild), so updates take minutes, not half an hour
	# a piece is "<position>:<data>"; it is only added when the stored upload is exactly that long,
	# so a piece the router never received (or received cut short) is sent again from the right place
	if [ "$OP" = up_chunk ]; then
		case "$ITEMS" in *:*) off=${ITEMS%%:*}; dat=${ITEMS#*:} ;; *) off=""; dat=$ITEMS ;; esac
		sz=$(wc -c < /tmp/divui.up 2> /dev/null | tr -cd '0-9'); sz=${sz:-0}
		ok=false
		if [ -z "$off" ] || [ "$off" = "$sz" ]; then
			printf '%s' "$dat" | tr -cd 'A-Za-z0-9+/=' >> /tmp/divui.up; ok=true
			d1=$(am_settings_get divui_d1 2> /dev/null)
			case "$d1" in "$ID:"*) printf '%s' "${d1#*:}" | tr -cd 'A-Za-z0-9+/=' >> /tmp/divui.up ;; esac
		fi
		sz=$(wc -c < /tmp/divui.up 2> /dev/null | tr -cd '0-9')
		mkdir -p "$WEB"; printf '{"id":"%s","ok":%s,"n":%s,"t":%s}' "$ID" "$ok" "${sz:-0}" "$(date +%s)" > "$WEB/ack.htm"
		return 0
	fi
	lock
	detect
	mkdir -p "$WEB"
	OK=true; MSG=""; N=0; SKIP=0; BAD=0; ROLLED=""
	case "$OP" in
		refresh) count_tick; gen_devices; MSG="Up to date" ;;
		add | remove)
			case "$LST" in allow | deny | wc) do_edit ;; *) OK=false; MSG="Unknown list" ;; esac ;;
		apply) restart_dns; MSG="DNS service restarted" ;;
		rebuild) do_rebuild ;;
		test) do_test "$ITEMS" ;;
		stats) do_stats ;;
		src_on | src_off) src_toggle "$OP" "$ITEMS" ;;
		src_update) src_update_all ;;
		src_sched) src_sched "$ITEMS" ;;
		src_add) src_add "$LST" "$ITEMS" ;;
		src_del) src_del "$ITEMS" ;;
		qlog) do_qlog "$ITEMS" ;;
		devices) gen_devices; MSG="ok" ;;
		pause) do_pause "$ITEMS" ;;
		sch_begin) : > /tmp/divui.schnew; MSG="ok" ;;
		sch_part) printf '%s' "$ITEMS" >> /tmp/divui.schnew; MSG="ok" ;;
		sch_commit) sched_commit ;;
		ss) do_ss "$ITEMS" ;;
		backup) do_backup ;;
		restore_finish) restore_finish "$LST" "$ITEMS" ;;
		health) do_health ;;
		lean) do_lean "$ITEMS" ;;
		safemode_off) safemode_off ;;
		cache) do_cache "$ITEMS" ;;
		logmode) do_logmode "$ITEMS" ;;
		fdns) do_fdns "$ITEMS" ;;
		devp) do_devp "$ITEMS" ;;
		divcheck) do_divcheck ;;
		bed) do_bed "$ITEMS" ;;
		dvact) do_dvact "$ITEMS" ;;
		dpause) do_dpause "$ITEMS" ;;
		koff) do_koff "$ITEMS" ;;
		ghcheck) do_ghcheck ;;
		ghupdate) do_ghupdate ;;
		dname) do_dname "$ITEMS" ;;
		focus) do_focus "$ITEMS" ;;
		report) count_tick; gen_report; MSG="Report updated." ;;
		devstats) count_tick; gen_devstats "${ITEMS%:*}" "${ITEMS##*:}" ;;
		svc_on) do_svc_on "$ITEMS" ;;
		notify) do_notify "$ITEMS" ;;
		bedx) do_bedx "$ITEMS" ;;
		divupdate)
			if dv_running; then MSG="Diversion is already updating."
			elif [ -z "$(div_bin)" ]; then OK=false; MSG="Diversion's script was not found."
			elif ! grep -q amtmupdate "$(div_bin)"; then OK=false; MSG="This Diversion version cannot be updated from here. Update it in amtm."
			elif div_check > /dev/null 2>&1; dvr=$?; [ "$dvr" = 2 ]; then OK=false; MSG=$(cut -d'|' -f4 "$DVCHK")
			elif [ "$dvr" = 1 ]; then MSG="Diversion $(div_version) is already the latest version, so nothing was installed."
			else : > "$WEB/divup.htm"; : > "$WEB/divup.out.htm"; sh "$0" dvjob > /dev/null 2>&1 & MSG="Updating Diversion in the background. Progress shows below."; fi
			;;
		swap)
			if swap_running; then MSG="The swap file is already being created."
			elif [ "$(swap_mb)" -gt 0 ]; then MSG="Swap is already on ($(swap_mb) MB)."
			else sh "$0" swapjob > /dev/null 2>&1 & MSG="Creating a 1 GB swap file in the background. This takes 2 to 5 minutes."; fi
			;;
		alerts_clear) : > "$DATA/alerts"; MSG="Alerts cleared" ;;
		backup_now) usb_backup manual ;;
		backups) gen_backups; MSG="ok" ;;
		backup_get) backup_get "$(echo "$ITEMS" | tr -cd 'a-z0-9.-')" ;;
		restore_local) restore_local "$(echo "$ITEMS" | tr -cd 'a-z0-9.-')" ;;
		svc_begin) : > /tmp/divui.svcnew; MSG="ok" ;;
		svc_part) printf '%s,' "$ITEMS" | tr -cd 'a-z0-9_,' >> /tmp/divui.svcnew; MSG="ok" ;;
		svc_commit) svc_commit ;;
		up_begin) : > /tmp/divui.up; MSG="Upload started" ;;
		up_chunk) printf '%s' "$ITEMS" | tr -cd 'A-Za-z0-9+/=' >> /tmp/divui.up; MSG="ok" ;;
		up_finish) up_finish "$LST" "$ITEMS" ;;
		*) OK=false; MSG="Unknown action" ;;
	esac
	if [ -n "$ROLLED" ]; then OK=false; MSG="That change made DNS fail, so it was undone automatically. See the alert on the Dashboard."; fi
	if [ -f "$SAFEF" ] && [ "$OP" != safemode_off ]; then OK=false; MSG="DNS failed, so DivUI switched to safe mode (its rules are off). See the Dashboard."; fi
	set_req "$ID" "$OK" "$MSG" "$N" "$SKIP" "$BAD"
	gen_status
	gen_sources
	gen_services
	gen_sched
	unlock
}

# ---------- install / mount ----------
mount_ui() {
	[ -f "$PAGE_SRC" ] || { log "page source missing"; return 1; }
	unmount_pages
	am_get_webui_page "$PAGE_SRC"
	if [ "$am_webui_page" = "none" ] || [ -z "$am_webui_page" ]; then
		log "no free web UI page slot"; echo "No free add-on page slot on this router."; return 1
	fi
	cp -f "$PAGE_SRC" "/www/user/$am_webui_page"
	# page script and stylesheet live next to the status files (cached by the browser per version)
	mkdir -p "$WEB"; for x in divui.js divui.css; do [ -f "$ADDON_DIR/$x" ] && cp -f "$ADDON_DIR/$x" "$WEB/$x"; done
	if [ ! -f /tmp/menuTree.js ]; then
		cp /www/require/modules/menuTree.js /tmp/
		mount -o bind /tmp/menuTree.js /www/require/modules/menuTree.js
	fi
	sed -i "/url: \"$am_webui_page\"/d" /tmp/menuTree.js
	sed -i "/url: \"Tools_OtherSettings.asp\", tabName:/a {url: \"$am_webui_page\", tabName: \"DivUI\"}," /tmp/menuTree.js
	umount /www/require/modules/menuTree.js 2>/dev/null
	mount -o bind /tmp/menuTree.js /www/require/modules/menuTree.js
	echo "$am_webui_page" > /tmp/divui.page
	mkdir -p "$WEB"
	pc=/jffs/scripts/dnsmasq.postconf; pl="$ADDON_DIR/divui.sh postconf \"\$1\" # $ADDON"
	if [ -f "$pc" ] && grep -Fqx "$pl" "$pc" && [ "$(tail -n 1 "$pc")" != "$pl" ]; then
		grep -Fvx "$pl" "$pc" > "$pc.tmp"; echo "$pl" >> "$pc.tmp"; cat "$pc.tmp" > "$pc"; rm -f "$pc.tmp"
	fi
	add_hook /jffs/scripts/firewall-start "$ADDON_DIR/divui.sh fw &"
	add_hook /jffs/scripts/nat-start "$ADDON_DIR/divui.sh fw &"
	dns_calibrate
	prof_apply > /dev/null 2>&1; fw_apply
	detect; gen_status; gen_sources; gen_services; gen_devices; gen_sched; gen_backups; apply_schedule; sched_cron
	dns_ok && [ ! -f "$GOOD/.when" ] && save_good
	# tell the owner the router started (once per boot)
	up=$(cut -d. -f1 /proc/uptime 2> /dev/null)
	if [ "${up:-9999}" -lt 900 ] && [ ! -f /tmp/divui.bootnoted ]; then touch /tmp/divui.bootnoted; alert info "Router started (it was off or restarted)."; fi
	log "mounted at $am_webui_page"
}
# Sunday morning: the weekly report by email (when alerts are on)
notify_report() {
	[ "$(nt_get on)" = 1 ] && [ -s "$WEB/report.htm" ] || return 0
	cat "$PEOPLEF" > /tmp/divui.np 2> /dev/null || : > /tmp/divui.np
	body=$(awk -F'|' 'FILENAME == "/tmp/divui.np" { n[$1] = $2; next }
		$1 == "W" { print "Week " $2 " to " $3; print ""; next }
		$1 == "P" { nm = ($2 in n) ? n[$2] : "Other devices"; gsub(/%20/, " ", nm); printf "%s: %d blocked of %d lookups", nm, $3, $4; if ($5 > 0) printf ", bedtime %dh %dm", $5 / 60, $5 % 60; if ($6 > 0) printf ", extra time %d min", $6; print "" }' /tmp/divui.np "$WEB/report.htm" 2> /dev/null)
	( mail_send "DivUI weekly report" "$body" ) > /dev/null 2>&1 &
}

add_hook() { # file line
	f=$1
	if [ ! -f "$f" ]; then printf '#!/bin/sh\n' > "$f"; fi
	if ! head -n 1 "$f" | grep -q '^#!'; then { echo '#!/bin/sh'; cat "$f"; } > "$f.tmp" && mv "$f.tmp" "$f"; fi
	grep -Fqx "$2 # $ADDON" "$f" || echo "$2 # $ADDON" >> "$f"
	chmod 755 "$f"
}

do_install() {
	if ! nvram get rc_support | grep -q am_addons; then echo "This firmware does not support add-on pages (needs Asuswrt-Merlin with add-on page support)."; exit 5; fi
	[ "$(nvram get jffs2_scripts)" = "1" ] || echo "WARNING: 'Enable JFFS custom scripts and configs' is off. Turn it on in Administration > System."
	[ -d "$DIV_DIR" ] || echo "WARNING: Diversion was not found at $DIV_DIR. Install it from amtm first."
	mkdir -p /jffs/scripts
	add_hook /jffs/scripts/services-start "$ADDON_DIR/divui.sh mount &"
	add_hook /jffs/scripts/service-event "$ADDON_DIR/divui.sh service_event \"\$@\" &"
	add_hook /jffs/scripts/dnsmasq.postconf "$ADDON_DIR/divui.sh postconf \"\$1\""
	mount_ui || exit 1
	# switch to the logging mode this version uses (count only by default)
	[ "$(log_want_state)" != "$(log_state)" ] && restart_dns
	div_check > /dev/null 2>&1 &
	ip=$(nvram get lan_ipaddr)
	echo ""
	echo "DivUI $VERSION installed."
	OK=true; MSG=""; detect; do_health > /dev/null 2>&1; echo "$MSG"
	echo "Open: http://$ip/$am_webui_page  (or Tools > DivUI in the router page)"
}

find_mounted_page() {
	for p in /www/user/user*.asp; do
		[ -f "$p" ] && grep -q "$MARK" "$p" && basename "$p"
	done
}

unmount_pages() {
	found=""
	for p in $(find_mounted_page); do
		found=1
		rm -f "/www/user/$p"
		[ -f /tmp/menuTree.js ] && sed -i "/url: \"$p\"/d" /tmp/menuTree.js
	done
	if [ -n "$found" ] && [ -f /tmp/menuTree.js ]; then
		umount /www/require/modules/menuTree.js 2>/dev/null
		mount -o bind /tmp/menuTree.js /www/require/modules/menuTree.js
	fi
}

do_uninstall() {
	unmount_pages
	cru d divui_update 2>/dev/null
	cru d divui_sched 2>/dev/null
	cru d divui_tick 2>/dev/null
	rm -f /tmp/divui.paused /tmp/divui.safemode
	# take Diversion's allowlist entries that came from DivUI lists back out
	detect
	if [ -s "$DATA/allow_added.txt" ] && [ -n "$ALLOW" ] && [ -f "$ALLOW" ]; then
		remove_domains "$DATA/allow_added.txt" "$ALLOW"
	fi
	prof_stop strict; prof_stop open; prof_stop focus; rm -f "$DEVRF" "$FDNSF" "$DPF" "$FOCUSF"
	dnsf_set 0; rm -f "$BEDF"; fw_apply
	rm -rf "$DATA"
	for f in /jffs/scripts/services-start /jffs/scripts/service-event /jffs/scripts/dnsmasq.postconf /jffs/scripts/firewall-start /jffs/scripts/nat-start; do
		[ -f "$f" ] && sed -i "/# $ADDON\$/d" "$f"
	done
	[ -f /jffs/addons/custom_settings.txt ] && sed -i '/^divui_/d' /jffs/addons/custom_settings.txt
	rm -rf /www/ext/$ADDON /www/user/$ADDON /tmp/divui.* "$LOCK"
	rm -rf "$ADDON_DIR"
	restart_dns
	echo "DivUI removed. Diversion itself was not touched."
}

case "$1" in
	install) do_install ;;
	uninstall) do_uninstall ;;
	mount)
		sleep 5; ensure_env; mount_ui
		# lists live on the USB drive; reload DNS once it is mounted
		i=0
		while [ "$i" -lt 30 ] && [ ! -f "$DATA/totals" ]; do sleep 5; i=$((i + 1)); done
		if { [ -s "$DATA/divui-block.hosts" ] || [ -s "$DATA/divui-wild.conf" ]; } && ! grep -q 'divui' "$DNSCONF" 2> /dev/null; then restart_dns; fi
		detect; gen_status; gen_sources ;;
	service_event)
		case "$3" in
			divui*)
				ensure_env
				# a command that crashes no longer leaves the page waiting or the lock held
				rm -f /tmp/divui.pcdone
				( process_cmd; echo ok > /tmp/divui.pcdone )
				if [ ! -f /tmp/divui.pcdone ]; then
					cid=$(am_settings_get divui_cmd | cut -d';' -f1 | tr -cd '0-9'); cop=$(am_settings_get divui_cmd | cut -d';' -f2 | tr -cd 'a-z_')
					set_req "${cid:-0}" false "Something went wrong running that command ($cop). Blocking keeps working. If it happens again, send the router log (grep divui /tmp/syslog.log)."
					log "command $cop crashed"
					gen_status; unlock
				fi
				;;
		esac ;;
	status) ensure_env; detect; gen_status; cat "$WEB/status.htm" ;;
	update) detect; ids=$(enabled_ids); [ -n "$ids" ] && ! job_running && src_job "$ids" ;;
	job) detect; src_job "$2" ;;
	fw) fw_apply ;;
	profkeep)
		# wait for the main DNS to come back, then restart the device profiles
		i=0
		while [ "$i" -lt 30 ]; do
			sleep 2; i=$((i + 1))
			[ -n "$(main_pid)" ] && break
		done
		sleep 2
		prof_apply || { PFAIL=${PFAIL# }; alert warn "A device profile could not restart after a DNS restart ($PFAIL). Those devices use normal blocking."; }
		;;
	swapjob) swap_job ;;
	dvjob) detect; dv_job ;;
	resume_at) resume_at "$2" ;;
	sched_tick) detect; sched_tick ;;
	tick) ensure_env; detect; ( do_tick ) || true ;;
	health) detect; OK=true; do_health; echo "$MSG"; cat "$WEB/health.htm" ;;
	postconf) do_postconf "$2" ;;
	*) echo "Usage: $0 install|uninstall|status" ;;
esac
