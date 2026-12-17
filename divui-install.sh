#!/bin/sh
# DivUI - web interface for Diversion on Asuswrt-Merlin
# Install or update:  sh divui-install.sh
# Uninstall:          sh /jffs/addons/divui/divui.sh uninstall
DIR=/jffs/addons/divui
if [ "$1" = "uninstall" ]; then [ -x "$DIR/divui.sh" ] && sh "$DIR/divui.sh" uninstall; exit; fi
DIVUI_NEW="4.3.3"
OLD=$(grep -m1 '^VERSION=' "$DIR/divui.sh" 2> /dev/null | cut -d'"' -f2)
echo "============================================================"
if [ -n "$OLD" ]; then echo "  DivUI v$DIVUI_NEW  (updating from v$OLD)"; else echo "  DivUI v$DIVUI_NEW  -  web interface for Diversion"; fi
echo "============================================================"
echo "  DISCLAIMER & BACKUP NOTICE:"
echo "  DivUI is an independent community add-on provided \"AS IS\""
echo "  without warranty of any kind (MIT license). It is not"
echo "  affiliated with or endorsed by ASUS, RMerlin (Asuswrt-Merlin)"
echo "  or thelonelycoder (Diversion, amtm)."
echo ""
echo "  DivUI was written largely with an AI assistant (Claude) and"
echo "  tested on an RT-AC87U. Other models are not tested yet."
echo ""
echo "  You assume all risk for installing third-party scripts on"
echo "  your router. Save a JFFS & NVRAM backup first"
echo "  (Administration -> Restore/Save/Upload Setting, or BACKUPMON)."
echo "  DivUI changes DNS and firewall rules; if DNS stops working"
echo "  after a change, it undoes the change by itself."
echo "============================================================"
# ask only when someone is at the keyboard (updates from the DivUI page run on their own)
if [ -t 0 ] && [ -z "$DIVUI_AUTO" ] && [ "$1" != "-y" ]; then
	printf 'Do you accept and wish to install DivUI v%s? [y/N]: ' "$DIVUI_NEW"
	read -r a
	case "$a" in y | Y | yes | YES | Yes) ;; *) echo "Cancelled. Nothing was changed."; exit 0 ;; esac
fi
mkdir -p "$DIR" || { echo "Cannot write to /jffs. Enable JFFS in Administration > System."; exit 1; }
cat > "$DIR/divui.sh" <<'DIVUI_SH_EOF'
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
DIVUI_SH_EOF
cat > "$DIR/catalog.txt" <<'DIVUI_CAT_EOF'
hz_light|wild|block|Ads & trackers|1|HaGeZi Multi Light|94k|https://raw.githubusercontent.com/hagezi/dns-blocklists/main/wildcard/light-onlydomains.txt|https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest/wildcard/light-onlydomains.txt|Safe all-round list: ads, tracking, metrics, some malware. Almost never breaks sites. Pick only one HaGeZi tier.
hz_promini|wild|block|Ads & trackers|0|HaGeZi Pro mini|105k|https://raw.githubusercontent.com/hagezi/dns-blocklists/main/wildcard/pro.mini-onlydomains.txt|https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest/wildcard/pro.mini-onlydomains.txt|Stronger blocking, size-optimised for routers. Rarely breaks things. Pick only one HaGeZi tier.
hz_multi|wild|block|Ads & trackers|0|HaGeZi Multi Normal|233k|https://raw.githubusercontent.com/hagezi/dns-blocklists/main/wildcard/multi-onlydomains.txt|https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest/wildcard/multi-onlydomains.txt|Full Normal list. Heavy for an RT-AC87U. Pick only one HaGeZi tier.
hz_pro|wild|block|Ads & trackers|0|HaGeZi Pro|282k|https://raw.githubusercontent.com/hagezi/dns-blocklists/main/wildcard/pro-onlydomains.txt|https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest/wildcard/pro-onlydomains.txt|Full Pro list. Very heavy for an RT-AC87U. Pick only one HaGeZi tier.
sb_unified|exact|block|Ads & trackers|0|StevenBlack Unified hosts|79k|https://raw.githubusercontent.com/StevenBlack/hosts/master/hosts||Classic adware and malware hosts file, widely used.
oisd_small|wild|block|Ads & trackers|0|OISD Small|?|https://small.oisd.nl/domainswild2|https://raw.githubusercontent.com/sjhgvr/oisd/main/domainswild2_small.txt|Focused mainly on ads, very low false positives. OISD Big already includes Small.
oisd_big|wild|block|Ads & trackers|0|OISD Big|?|https://big.oisd.nl/domainswild2|https://raw.githubusercontent.com/sjhgvr/oisd/main/domainswild2_big.txt|Ads, app ads, phishing, malware, tracking. Large.
adg_dns|wild|block|Ads & trackers|0|AdGuard DNS filter|?|https://adguardteam.github.io/AdGuardSDNSFilter/Filters/filter.txt||The list used by AdGuard DNS. Exception rules are skipped.
pgl|exact|block|Ads & trackers|0|Peter Lowe's ad servers|?|https://pgl.yoyo.org/adservers/serverlist.php?hostformat=hosts&showintro=0&mimetype=plaintext||Small, long-running list of ad and tracking servers.
hz_popup|wild|block|Ads & trackers|0|HaGeZi Pop-up ads|73k|https://raw.githubusercontent.com/hagezi/dns-blocklists/main/wildcard/popupads-onlydomains.txt|https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest/wildcard/popupads-onlydomains.txt|Annoying pop-up and pop-under ads.
hz_tifmini|wild|block|Security|0|HaGeZi Threat Intelligence mini|199k|https://raw.githubusercontent.com/hagezi/dns-blocklists/main/wildcard/tif.mini-onlydomains.txt|https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest/wildcard/tif.mini-onlydomains.txt|Malware, phishing, scam and command-and-control domains. Heavy.
urlhaus|exact|block|Security|1|URLhaus malware domains|?|https://malware-filter.gitlab.io/malware-filter/urlhaus-filter-domains-online.txt|https://curbengh.github.io/malware-filter/urlhaus-filter-domains-online.txt|Active malware sites from abuse.ch URLhaus, via the malware-filter project. Small.
hz_doh|wild|block|Security|0|Encrypted DNS (DoH) servers|4k|https://raw.githubusercontent.com/hagezi/dns-blocklists/main/wildcard/doh-onlydomains.txt|https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest/wildcard/doh-onlydomains.txt|Stops phones and browsers from bypassing your ad blocker with encrypted DNS.
hz_bypass|wild|block|Security|0|DoH, VPN, Tor and proxy bypass|17k|https://raw.githubusercontent.com/hagezi/dns-blocklists/main/wildcard/doh-vpn-proxy-bypass-onlydomains.txt|https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest/wildcard/doh-vpn-proxy-bypass-onlydomains.txt|Also blocks VPN and proxy services. Will break VPN apps.
hz_n_samsung|wild|block|Device tracking|0|Samsung (Smart TV, phones)|?|https://raw.githubusercontent.com/hagezi/dns-blocklists/main/wildcard/native.samsung-onlydomains.txt|https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest/wildcard/native.samsung-onlydomains.txt|Samsung's built-in tracking and telemetry.
hz_n_lg|wild|block|Device tracking|0|LG webOS (Smart TV)|?|https://raw.githubusercontent.com/hagezi/dns-blocklists/main/wildcard/native.lgwebos-onlydomains.txt|https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest/wildcard/native.lgwebos-onlydomains.txt|LG TV tracking and ads.
hz_n_amazon|wild|block|Device tracking|0|Amazon (Fire TV, Alexa)|?|https://raw.githubusercontent.com/hagezi/dns-blocklists/main/wildcard/native.amazon-onlydomains.txt|https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest/wildcard/native.amazon-onlydomains.txt|Amazon device tracking.
hz_n_apple|wild|block|Device tracking|0|Apple|?|https://raw.githubusercontent.com/hagezi/dns-blocklists/main/wildcard/native.apple-onlydomains.txt|https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest/wildcard/native.apple-onlydomains.txt|Apple telemetry.
hz_n_ms|wild|block|Device tracking|0|Windows and Office|?|https://raw.githubusercontent.com/hagezi/dns-blocklists/main/wildcard/native.winoffice-onlydomains.txt|https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest/wildcard/native.winoffice-onlydomains.txt|Microsoft Windows and Office telemetry.
hz_n_xiaomi|wild|block|Device tracking|0|Xiaomi|?|https://raw.githubusercontent.com/hagezi/dns-blocklists/main/wildcard/native.xiaomi-onlydomains.txt|https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest/wildcard/native.xiaomi-onlydomains.txt|Xiaomi phone and device tracking.
hz_n_huawei|wild|block|Device tracking|0|Huawei|?|https://raw.githubusercontent.com/hagezi/dns-blocklists/main/wildcard/native.huawei-onlydomains.txt|https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest/wildcard/native.huawei-onlydomains.txt|Huawei device tracking.
hz_n_tiktok|wild|block|Device tracking|0|TikTok tracking|?|https://raw.githubusercontent.com/hagezi/dns-blocklists/main/wildcard/native.tiktok-onlydomains.txt|https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest/wildcard/native.tiktok-onlydomains.txt|TikTok's tracking domains. The app keeps working.
hz_n_roku|wild|block|Device tracking|0|Roku|?|https://raw.githubusercontent.com/hagezi/dns-blocklists/main/wildcard/native.roku-onlydomains.txt|https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest/wildcard/native.roku-onlydomains.txt|Roku tracking.
sb_gambling|exact|block|Content filters|0|Gambling (StevenBlack)|7k|https://raw.githubusercontent.com/StevenBlack/hosts/master/alternates/gambling-only/hosts||Betting and casino sites.
hz_gamblingmini|wild|block|Content filters|0|Gambling (HaGeZi mini)|58k|https://raw.githubusercontent.com/hagezi/dns-blocklists/main/wildcard/gambling.mini-onlydomains.txt|https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest/wildcard/gambling.mini-onlydomains.txt|Larger gambling list, includes subdomains.
sb_porn|exact|block|Content filters|0|Adult content (StevenBlack)|77k|https://raw.githubusercontent.com/StevenBlack/hosts/master/alternates/porn-only/hosts||Pornography sites. Useful for family networks.
sb_social|exact|block|Content filters|0|Social media (StevenBlack)|4k|https://raw.githubusercontent.com/StevenBlack/hosts/master/alternates/social-only/hosts||Blocks Facebook, Instagram, TikTok, X and others completely.
sb_fakenews|exact|block|Content filters|0|Fake news (StevenBlack)|2k|https://raw.githubusercontent.com/StevenBlack/hosts/master/alternates/fakenews-only/hosts||Known fake news sites.
an_white|exact|allow|Allowlists|1|anudeepND common allowlist|191|https://raw.githubusercontent.com/anudeepND/whitelist/master/domains/whitelist.txt||Fixes common breakage such as YouTube history and news-site videos. No ad or tracking domains.
an_optional|exact|allow|Allowlists|0|anudeepND optional allowlist|?|https://raw.githubusercontent.com/anudeepND/whitelist/master/domains/optional-list.txt||Domains some specific services need. May include a few trackers.
an_referral|exact|allow|Allowlists|0|anudeepND referral and deal sites|75|https://raw.githubusercontent.com/anudeepND/whitelist/master/domains/referral-sites.txt||Only for deal or cashback sites like Slickdeals. Unblocks trackers such as doubleclick.net.
DIVUI_CAT_EOF
cat > "$DIR/services.txt" <<'DIVUI_SVC_EOF'
facebook|Social media|Facebook|||aboutfacebook.com,accessfacebookfromschool.com,accountkit.com,acebooik.com,acebook.com,advancediddetection.com,askfacebook.net,askfacebook.org,atdmt2.com,atlasdmt.com,atlasonepoint.com,atscaleconference.com,botorch.org,buck.build,buckbuild.com,buyingfacebooklikes.com,careersatfb.com,celebgramme.com,china-facebook.com,click-url.com,como-hackearfacebook.com,componentkit.org,crowdtangle.com,dacebook.com,dlfacebook.com,dotfacebook.com,dotfacebook.net,draftjs.org,expresswifi.com,f8.com,faacebok.com,faacebook.com,faasbook.com,facbebook.com,facbeok.com,facboo.com,facbook.com,facbool.com,facboox.com,faccebook.com,faccebookk.com,facdbook.com,facdebook.com,face-book.com,faceabook.com,facebboc.com,facebbook.com,facebboook.com,facebcook.com,facebdok.com,facebgook.com,facebhook.com,facebkkk.com,facebo-ok.com,faceboak.com,facebock.com,facebocke.com,facebof.com,faceboik.com,facebok.com,facebokbook.com,facebokc.com,facebokk.com,facebokok.com,faceboks.com,facebol.com,facebolk.com,facebomok.com,faceboo.com,facebooa.com,faceboob.com,faceboobok.com,facebooc.com,faceboock.com,facebood.com,facebooe.com,faceboof.com,facebooi.com,facebooik.com,facebooik.org,facebooj.com,facebook-corp.com,facebook-covid-19.com,facebook-ebook.com,facebook-forum.com,facebook-hardware.com,facebook-inc.com,facebook-login.com,facebook-newsroom.com,facebook-newsroom.org,facebook-pmdcenter.com,facebook-pmdcenter.net,facebook-pmdcenter.org,facebook-privacy.com,facebook-program.com,facebook-studio.com,facebook-support.org,facebook-texas-holdem.com,facebook-texas-holdem.net,facebook.br,facebook.ca,facebook.cc,facebook.com,facebook.design,facebook.hu,facebook.in,facebook.net,facebook.nl,facebook.org,facebook.se,facebook.shop,facebook.tv,facebook.us,facebook.wang,facebook123.org,facebook30.com,facebook30.net,facebook30.org,facebook4business.com,facebookads.com,facebookadvertisingsecrets.com,facebookappcenter.info,facebookappcenter.net,facebookappcenter.org,facebookatschool.com,facebookawards.com,facebookblueprint.net,facebookbrand.com,facebookbrand.net,facebookcanadianelectionintegrityinitiative.com,facebookcareer.com,facebookcheats.com,facebookck.com,facebookclub.com,facebookcom.com,facebookconnect.com,facebookconsultant.org,facebookcoronavirus.com,facebookcovers.org,facebookcredits.info,facebookdating.net,facebookdevelopergarage.com,facebookdusexe.org,facebookemail.com,facebookenespanol.com,facebookexchange.com,facebookexchange.net,facebookfacebook.com,facebookflow.com,facebookgames.com,facebookgraphsearch.com,facebookgraphsearch.info,facebookgroups.com,facebookhome.cc,facebookhome.com,facebookhome.info,facebookhub.com,facebooki.com,facebookinc.com,facebookland.com,facebooklikeexchange.com,facebooklive.com,facebooklivestaging.net,facebooklivestaging.org,facebooklogin.com,facebooklogin.info,facebookloginhelp.net,facebooklogs.com,facebookmail.com,facebookmail.tv,facebookmanager.info,facebookmarketing.info,facebookmarketingpartner.com,facebookmarketingpartners.com,facebookmobile.com,facebookmsn.com,facebooknews.com,facebooknfl.com,facebooknude.com,facebookofsex.com,facebookook.com,facebookpaper.com,facebookpay.com,facebookphonenumber.net,facebookphoto.com,facebookphotos.com,facebookpmdcenter.com,facebookpoke.net,facebookpoke.org,facebookpoker.info,facebookpokerchips.info,facebookporn.net,facebookporn.org,facebookporno.net,facebookportal.com,facebooks.com,facebooksafety.com,facebooksecurity.net,facebookshop.com,facebooksignup.net,facebooksite.net,facebookstories.com,facebookstudios.net,facebookstudios.org,facebooksupplier.com,facebooksuppliers.com,facebookswagemea.com,facebookswagstore.com,facebooksz.com,facebookthreads.net,facebooktv.net,facebooktv.org,facebookvacation.com,facebookw.com,facebookwork.com,facebookworld.com,facebool.com,facebool.info,facebooll.com,faceboom.com,faceboon.com,faceboonk.com,faceboooik.com,faceboook.com,faceboop.com,faceboot.com,faceboox.com,facebopk.com,facebpook.com,facebuk.com,facebuok.com,facebvook.com,facebyook.com,facebzook.com,facecbgook.com,facecbook.com,facecbook.org,facecook.com,facecook.org,facedbook.com,faceebok.com,faceebook.com,faceebot.com,facegbok.com,facegbook.com,faceobk.com,faceobok.com,faceobook.com,faceook.com,facerbooik.com,facerbook.com,facesbooc.com,facesounds.com,facetook.com,facevbook.com,facewbook.co,facewook.com,facfacebook.com,facfebook.com,faciometrics.com,fackebook.com,facnbook.com,facrbook.com,facvebook.com,facwebook.com,facxebook.com,fadebook.com,faebok.com,faebook.com,faebookc.com,faeboook.com,faecebok.com,faesebook.com,fafacebook.com,faicbooc.com,fasebokk.com,fasebook.com,faseboox.com,fasttext.cc,favebook.com,faycbok.com,fb.careers,fb.com,fb.gg,fb.me,fb.watch,fbacebook.com,fbbmarket.com,fbboostyourbusiness.com,fbcdn.com,fbcdn.net,fbf8.com,fbfeedback.com,fbhome.com,fbidb.io,fbinc.com,fbinfer.com,fbinnovation.com,fblitho.com,fbmarketing.com,fbmessenger.com,fbredex.com,fbreg.com,fbrell.com,fbrpms.com,fbsbx.com,fbsbx.net,fbsupport-covid.net,fbthirdpartypixel.com,fbthirdpartypixel.net,fbthirdpartypixel.org,fburl.com,fbwat.ch,fbworkmail.com,fcacebook.com,fcaebook.com,fcebook.com,fcebookk.com,fcfacebook.com,fdacebook.info,feacboo.com,feacbook.com,feacbooke.com,feacebook.com,fecbbok.com,fecbooc.com,fecbook.com,feceboock.com,fecebook.net,feceboox.com,fececbook.com,feook.com,ferabook.com,fescebook.com,fesebook.com,ffacebook.com,fgacebook.com,ficeboock.com,flow.dev,flow.org,flowtype.org,fmcebook.com,fnacebook.com,fosebook.com,fpacebook.com,fqcebook.com,fracebook.com,freeb.com,freebasics.com,freebasics.net,freebs.com,freefacebook.com,freefacebook.net,freefacebookads.net,freefblikes.com,freindfeed.com,frescolib.org,friendbook.info,friendfed.com,friendfeed-api.com,friendfeed-media.com,friendfeed.com,friendfeedmedia.com,fsacebok.com,fscebook.com,fundraisingwithfacebook.com,funnyfacebook.org,futureofbusinesssurvey.org,gacebook.com,gameroom.com,gfacecbook.com,groups.com,hackerfacebook.com,hackfacebook.com,hackfacebookid.com,hacklang.org,hhvm.com,hifacebook.info,howtohackfacebook-account.com,hsfacebook.com,httpfacebook.com,httpsfacebook.com,httpwwwfacebook.com,i.org,internet.org,klik.me,liverail.com,liverail.tv,login-account.net,m.me,makeitopen.com,markzuckerberg.com,mcrouter.net,mcrouter.org,messenger.com,messengerdevelopers.com,midentsolutions.com,mobilefacebook.com,moneywithfacebook.com,myfbfans.com,nbabot.net,newsfeed.com,nextstop.com,ogp.me,online-deals.net,opencreate.org,opengraphprotocol.com,opengraphprotocol.org,parse.com,pyrobot.org,reachtheworldonfacebook.com,react.com,reactjs.com,reactjs.org,recoiljs.org,redkix.com,rocksdb.com,rocksdb.net,rocksdb.org,shopfacebook.com,sportsfacebook.com,sportstream.com,supportfacebook.com,terragraph.com,thefacebook.com,thefacebook.net,thefind.com,toplayerserver.com,viewpointsfromfacebook.com,whyfacebook.com,workplace.com,workplaceusecases.com,worldhack.com,www-facebook.com,wwwfacebok.com,wwwfacebook.com,wwwmfacebook.com,yogalayout.com,zuckerberg.com,zuckerberg.net,fbcdn-a.akamaihd.net
instagram|Social media|Instagram|||achat-followers-instagram.com,acheter-followers-instagram.com,acheterdesfollowersinstagram.com,acheterfollowersinstagram.com,bookstagram.com,carstagram.com,cdninstagram.com,chickstagram.com,ig.me,igcdn.com,igsonar.com,igtv.com,imstagram.com,imtagram.com,instaadder.com,instachecker.com,instafallow.com,instafollower.com,instagainer.com,instagda.com,instagify.com,instagmania.com,instagor.com,instagram-brand.com,instagram-engineering.com,instagram-help.com,instagram-press.com,instagram-press.net,instagram.com,instagramci.com,instagramcn.com,instagramdi.com,instagramhashtags.net,instagramhilecim.com,instagramhilesi.org,instagramium.com,instagramizlenme.com,instagramkusu.com,instagramlogin.com,instagramm.com,instagramn.com,instagrampartners.com,instagramphoto.com,instagramq.com,instagramsepeti.com,instagramtakipcisatinal.net,instagramtakiphilesi.com,instagramtips.com,instagramtr.com,instagran.com,instagranm.com,instagrem.com,instagrm.com,instagtram.com,instagy.com,instamgram.com,instangram.com,instanttelegram.com,instaplayer.net,instastyle.tv,instgram.com,intagram.com,intagrm.com,intgram.com,kingstagram.com,lnstagram-help.com,theinstagramhack.com,oninstagram.com,online-instagram.com,onlineinstagram.com,web-instagram.net,wwwinstagram.com
tiktok|Social media|TikTok|||p16-tiktokcdn-com.akamaized.net,amemv.com,bdurl.com,bytecdn.cn,bytedance.map.fastly.net,bytedapm.com,bytegoofy.com,byteimg.com,byteoversea.com,bytescm.com,douyin.com,douyincdn.com,douyinpic.com,douyinliving.com,douyinstatic.com,douyinvod.com,huoshan.com,huoshanstatic.com,huoshanzhibo.com,muscdn.com,musical.ly,pstatp.com,snssdk.com,tiktok.com,tiktokcdn.com,tiktokv.com,tiktokv.eu,tiktokcdn-us.com,ttlivecdn.com.c.bytefcdn-oversea.com,ttlivecdn.com,tiktokcdn-eu.com,tiktokcdn-eu.com.ttdns3.com,tiktok.tps.dv.tech,zijieapi.com,tiktokrow-cdn.com
snapchat|Social media|Snapchat|||snapchat.com,sc-cdn.net,snap-dev.net,snapkit.co,snapads.com,impala-media-production.s3.amazonaws.com
x_twitter|Social media|X (Twitter)|||ads-twitter.com,cms-twdigitalassets.com,periscope.tv,pscp.tv,t.co,tellapart.com,tweetdeck.com,twimg.com,twitpic.com,twitter.biz,twitter.com,twitter.jp,twittercommunity.com,twitterflightschool.com,twitterinc.com,twitteroauth.com,twitterstat.us,twtrdns.net,twttr.com,twttr.net,twvid.com,vine.co,x.com
reddit|Social media|Reddit|||reddit.com,redditstatic.com,redditmail.com,redditmedia.com,redd.it
pinterest|Social media|Pinterest|||pin.it,pinimg.com,pinterest.at,pinterest.be,pinterest.ca,pinterest.ch,pinterest.cl,pinterest.co,pinterest.co.at,pinterest.co.in,pinterest.co.kr,pinterest.co.nz,pinterest.co.uk,pinterest.com,pinterest.com.au,pinterest.com.bo,pinterest.com.ec,pinterest.com.mx,pinterest.com.pe,pinterest.com.py,pinterest.com.uy,pinterest.com.vn,pinterest.de,pinterest.dk,pinterest.ec,pinterest.engineering,pinterest.es,pinterest.fr,pinterest.hu,pinterest.id,pinterest.ie,pinterest.in,pinterest.info,pinterest.it,pinterest.jp,pinterest.kr,pinterest.mx,pinterest.nl,pinterest.nz,pinterest.pe,pinterest.ph,pinterest.pt,pinterest.ru,pinterest.se,pinterest.th,pinterest.tw,pinterest.uk,pinterest.vn,pinterestmail.com
tumblr|Social media|Tumblr|||tumblr.com
threads|Social media|Threads|partial|Threads shares servers with Instagram. Block Instagram too to stop the app fully.|threads.net,threads.com
bluesky|Social media|Bluesky|||bsky.app,bsky.social
mastodon|Social media|Mastodon|partial|Mastodon has thousands of independent servers. The biggest ones are blocked.|mastodon.social,mastodon.online,mstdn.jp,mstdn.social,mas.to,mastodon.world,mastodon.sdf.org,universeodon.com,techhub.social,mastodonapp.uk,masto.ai,mastodon.uno,mstdn.party,mastodon.top,infosec.exchange,hachyderm.io,sfba.social,ohai.social,mastodon.nl,troet.cafe,m.cmx.im,mindly.social,kolektiva.social,mstdn.ca,toot.community,mastodon.scot,nerdculture.de,mastodon.au,ioc.exchange,aus.social,tkz.one,social.vivaldi.net,ravenation.club,wxw.moe,piaille.fr,mastodon.ie,mastouille.fr,mastodon.bida.im,mastodon.com.tr,masto.nu,nrw.social,mastodontech.de,o3o.ca,det.social,mastodon.nu,glasgow.social,masto.es,theblower.au,sueden.social,toot.wales,noc.social,ieji.de,norden.social,mathstodon.xyz,mastodon.green,social.cologne,awscommunity.social,social.linux.pizza,indieweb.social,muenchen.social,mastodon.iriseden.eu,ruhr.social,mstdn.plus,hessen.social,climatejustice.social,tech.lgbt,social.anoxinon.de,mastodon.nz,social.dev-wiki.de,toot.io,socel.net,hostux.social,h4.io,mastodont.cat,cyberplace.social,masto.pt,livellosegreto.it,union.place,urbanists.social,social.politicaconciencia.org,pol.social,metalhead.club,lou.lt,ruby.social,mastodontti.fi,toot.aquilenet.fr,stranger.social,toot.funami.tech,rollenspiel.social,lor.sh,defcon.social,mastodon.eus,wien.rocks,muenster.im,todon.eu,mastodon.zaclys.com,cupoftea.social
9gag|Social media|9GAG|||9cache.com,9gag.com
4chan|Social media|4chan|||4chan.org,4channel.org,4cdn.org
amino|Social media|Amino|||aminoapps.com
clubhouse|Social media|Clubhouse|||clubhouse.com,clubhouseapi.com
vk|Social media|VK|||mvk.com,userapi.com,vk-cdn.me,vk-cdn.net,vk-portal.net,vk.cc,vk.com,vk.design,vk.link,vk.me,vkcache.com,vkgo.app,vklive.app,vkmessenger.com,vkmessenger.app,vkontakte.ru,vkuseraudio.com,vkuserlive.net,vkuservideo.com,vkuservideo.net
weibo|Social media|Weibo|||wbimg.com,wbimg.cn,wcdn.cn,weibo.cn,weibo.com,weibo.com.cn,weibocdn.com
wechat|Social media|WeChat|||wechat.com,weixin.qq.com,weixin.qq.com.cn,weixinbridge.com,wx.qq.com
douban|Social media|Douban|||douban.com,douban.fm,doubanio.com
zhihu|Social media|Zhihu|||zhihu.com,zhimg.com
linkedin|Social media|LinkedIn|||bizographics.com,cs1404.wpc.epsiloncdn.net,cs767.wpc.epsiloncdn.net,l-0005.dc-msedge.net,l-0005.l-dc-msedge.net,l-0005.l-msedge.net,l-0015.l-msedge.net,licdn.cn,licdn.com,linkedin.at,linkedin.be,linkedin.cn,linkedin.com,linkedin.nl,linkedin.qtlcdn.com,lnkd.in
flickr|Social media|Flickr|||flic.kr,flickr.com,flickr.net,flickrprints.com,flickrpro.com,staticflickr.com
500px|Social media|500px|||500px.com,500px.org
ok_ru|Social media|OK.ru|||ok.ru,insideok.ru,ok.games,okcdn.ru,oktech.ru,st.mycdn.me
odysee|Social media|Odysee|||odysee.tv,odysee.com,odysee.live,odycdn.com
whatsapp|Messaging & calls|WhatsApp|||wa.me,whatsapp-plus.info,whatsapp-plus.me,whatsapp-plus.net,whatsapp.cc,whatsapp.com,whatsapp.info,whatsapp.net,whatsapp.org,whatsapp.tv,whatsappbrand.com
telegram|Messaging & calls|Telegram|partial|Telegram can fall back to direct IP connections.|comments.app,contest.com,graph.org,quiz.directory,t.me,tdesktop.com,telega.one,telegra.ph,telegram-cdn.org,telegram.dog,telegram.me,telegram.org,telegram.space,telesco.pe,tg.dev,tx.me,usercontent.dev
discord|Messaging & calls|Discord|||dis.gd,discord.co,discord.com,discord.design,discord.dev,discord.gg,discord.gift,discord.gifts,discord.media,discord.new,discord.store,discord.tools,discord-activities.com,discordactivities.com,discordapp.com,discordapp.net,discordmerch.com,discordpartygames.com,discordsays.com,discordstatus.com,airhorn.solutions,airhornbot.com,bigbeans.solutions,watchanimeattheoffice.com,discordapp.io,discordcdn.com,hammerandchisel.ssl.zendesk.com
messenger|Messaging & calls|Messenger|partial|Messenger shares servers with Facebook. Block Facebook too to stop the app fully.|messenger.com,m.me,msngr.com,fbsbx.com
signal|Messaging & calls|Signal|partial|Signal has a built-in censorship workaround.|signal.org,whispersystems.org
viber|Messaging & calls|Viber|||viber.com
line|Messaging & calls|LINE|||gcld-line.com,lin.ee,line-apps-beta.com,line-apps-rc.com,line-apps.com,line-cdn.net,line-scdn.net,line.biz,line.me,line.naver.jp,linecorp.com,linefriends.com,linefriends.com.tw,linegame.jp,linemobile.com,linemyshop.com,lineshoppingseller.com,linetv.tw
kik|Messaging & calls|Kik|||kik.com
slack|Messaging & calls|Slack|||slack.com,slackb.com,slack-edge.com,slack-imgs.com
microsoft_teams|Messaging & calls|Microsoft Teams|||teams.microsoft.com,teams.live.com,teams.cdn.office.net
skype|Messaging & calls|Skype|||skype.com,skype.net,skypeassets.com,skypeassets.net,edge-skype-com.s-0001.s-msedge.net,skype-edf.akadns.net,skypedata.akadns.net
zoom|Messaging & calls|Zoom|||zoom.us,zoom.com,zoomgov.com,zoom.com.cn
google_meet|Messaging & calls|Google Meet|||meet.google.com,hangouts.google.com
facetime|Messaging & calls|FaceTime|partial|FaceTime runs on Apple servers shared with iMessage and iCloud, so only part of it can be blocked.|facetime.apple.com
qq|Messaging & calls|QQ|||qq-video.cdn-go.cn,url.cn
mail_ru|Messaging & calls|Mail.ru|||imgsmail.ru,mail.ru,mycdn.me
youtube|Video & streaming|YouTube|||googlevideo.com,wide-youtube.l.google.com,withyoutube.com,youtu.be,youtube-nocookie.com,youtube-ui.l.google.com,youtube.ae,youtube.al,youtube.am,youtube.at,youtube.az,youtube.ba,youtube.be,youtube.bg,youtube.bh,youtube.bo,youtube.by,youtube.ca,youtube.cat,youtube.ch,youtube.cl,youtube.co,youtube.co.ae,youtube.co.at,youtube.co.cr,youtube.co.hu,youtube.co.id,youtube.co.il,youtube.co.in,youtube.co.jp,youtube.co.ke,youtube.co.kr,youtube.co.ma,youtube.co.nz,youtube.co.th,youtube.co.tz,youtube.co.ug,youtube.co.uk,youtube.co.ve,youtube.co.za,youtube.co.zw,youtube.com,youtube.com.ar,youtube.com.au,youtube.com.az,youtube.com.bd,youtube.com.bh,youtube.com.bo,youtube.com.br,youtube.com.by,youtube.com.co,youtube.com.do,youtube.com.ec,youtube.com.ee,youtube.com.eg,youtube.com.es,youtube.com.gh,youtube.com.gr,youtube.com.gt,youtube.com.hk,youtube.com.hn,youtube.com.hr,youtube.com.jm,youtube.com.jo,youtube.com.kw,youtube.com.lb,youtube.com.lv,youtube.com.ly,youtube.com.mk,youtube.com.mt,youtube.com.mx,youtube.com.my,youtube.com.ng,youtube.com.ni,youtube.com.om,youtube.com.pa,youtube.com.pe,youtube.com.ph,youtube.com.pk,youtube.com.pt,youtube.com.py,youtube.com.qa,youtube.com.ro,youtube.com.sa,youtube.com.sg,youtube.com.sv,youtube.com.tn,youtube.com.tr,youtube.com.tw,youtube.com.ua,youtube.com.uy,youtube.com.ve,youtube.cr,youtube.cz,youtube.de,youtube.dk,youtube.ee,youtube.es,youtube.fi,youtube.fr,youtube.ge,youtube.googleapis.com,youtube.gr,youtube.gt,youtube.hk,youtube.hr,youtube.hu,youtube.ie,youtube.in,youtube.iq,youtube.is,youtube.it,youtube.jo,youtube.jp,youtube.kr,youtube.kz,youtube.la,youtube.lk,youtube.lt,youtube.lu,youtube.lv,youtube.ly,youtube.ma,youtube.md,youtube.me,youtube.mk,youtube.mn,youtube.mx,youtube.my,youtube.ng,youtube.ni,youtube.nl,youtube.no,youtube.pa,youtube.pe,youtube.ph,youtube.pk,youtube.pl,youtube.pr,youtube.pt,youtube.qa,youtube.ro,youtube.rs,youtube.ru,youtube.sa,youtube.se,youtube.sg,youtube.si,youtube.sk,youtube.sn,youtube.soy,youtube.sv,youtube.tn,youtube.tv,youtube.ua,youtube.ug,youtube.uy,youtube.vn,youtubeeducation.com,youtubeembeddedplayer.googleapis.com,youtubefanfest.com,youtubegaming.com,youtubego.co.id,youtubego.co.in,youtubego.com,youtubego.com.br,youtubego.id,youtubego.in,youtubei.googleapis.com,youtubekids.com,youtubemobilesupport.com,yt.be,ytimg.com
netflix|Video & streaming|Netflix|||netflix.com.edgesuite.net,fast.com,netflix.ca,netflix.com,netflix.net,netflixdnstest1.com,netflixdnstest10.com,netflixdnstest2.com,netflixdnstest3.com,netflixdnstest4.com,netflixdnstest5.com,netflixdnstest6.com,netflixdnstest7.com,netflixdnstest8.com,netflixdnstest9.com,netflixinvestor.com,netflixtechblog.com,nflxext.com,nflximg.com,nflximg.net,nflxsearch.net,nflxso.net,nflxvideo.net
disney|Video & streaming|Disney+|||disney-plus.net,disneyplus.com,disney.playback.edge.bamgrid.com,media.dssott.com,disneynow.com,hotstar.com,star.playback.edge.bamgrid.com,starplus.com
amazon_prime_video|Video & streaming|Amazon Prime Video|||amazonprimevideo.cn,amazonprimevideo.com.cn,amazonprimevideos.com,primevideo.cc,primevideo.com,primevideo.info,primevideo.org,primevideo.tv,amazonvideo.cc,amazonvideo.com,amazonvideodirect.com,prime-video.com,music.amazon.com,music.amazon.co.uk,music.amazon.in,amazonmusic.com,music.a2z.com,aiv-delivery.net,atv-ext.amazon.com,atv-ext-eu.amazon.com,atv-ext-fe.amazon.com,atv-ps.amazon.com,atv-ps-eu.amazon.com,atv-ps-eu.amazon.co.uk,atv-ps-fe.amazon.co.jp,atv-ps-fe.amazon.com,av-eu.amazon.com,av-na.amazon.com,video.a2z.com
hulu|Video & streaming|Hulu|||hulu.com
hbo_max|Video & streaming|HBO Max|||hbo.com,hbogo.co.th,hbogo.com,hbogo.eu,hbogoasia.com,hbogoasia.id,hbogoasia.ph,hbomax-images.warnermediacdn.com,hbomax.com,hbomaxcdn.com,hbonow.com,maxgo.com,max.com
apple_tv|Video & streaming|Apple TV+|partial|Apple TV+ shares servers with the App Store, so only the main site and app endpoints are blocked.|tv.apple.com
paramount|Video & streaming|Paramount+|||paramountplus.com,pplusstatic.com
peacock|Video & streaming|Peacock|||peacocktv.com,peacock.com
crunchyroll|Video & streaming|Crunchyroll|||gccrunchyroll.com,crunchyroll.com
twitch|Video & streaming|Twitch|||ext-twitch.tv,jtvnw.net,ttvnw.net,twitch.tv,twitchcdn.net,twitchsvc.net
vimeo|Video & streaming|Vimeo|||vhx.tv,vhxqa1.com,vhxqa2.com,vhxqa3.com,vhxqa4.com,vhxqa6.com,vimeo-staging.com,vimeo-staging2.com,vimeo.com,vimeo.fr,vimeobusiness.com,vimeocdn.com,vimeogoods.com,vimeoondemand.com,vimeostatus.com,livestream.com
dailymotion|Video & streaming|Dailymotion|||dailymotion.com,dm-event.net,dmcdn.net
bigo_live|Video & streaming|Bigo Live|||bigolive.tv,bigo.tv,bigovideo.tv,bigo.sg
rakuten_viki|Video & streaming|Rakuten Viki|||viki.com,viki.io,m-content-viki.s.llnwi.net
plex|Video & streaming|Plex|||plexapp.com,plex.bz,plex.direct,plex.tv
spotify|Music & audio|Spotify|||audio-ak-spotify-com.akamaized.net,audio4-ak-spotify-com.akamaized.net,heads-ak-spotify-com.akamaized.net,heads4-ak-spotify-com.akamaized.net,spotify.com.edgesuite.net,spotify.map.fastly.net,spotify.map.fastlylb.net,byspotify.com,pscdn.co,scdn.co,spoti.fi,spotify-everywhere.com,spotify.com,spotify.design,spotifycdn.com,spotifycdn.net,spotifycharts.com,spotifycodes.com,spotifyforbrands.com,spotifyjobs.com,video-ak.cdn.spotify.com,video-akpcw.spotifycdn.com.edgesuite.net,eip-ntt.video-ak.cdn.spotify.com.akahost.net,video-akpcw.spotifycdn.com,video-fa.scdn.co,video-akpcw-cdn-spotify-com.akamaized.net
soundcloud|Music & audio|SoundCloud|||soundcloud.com,sndcdn.com
tidal|Music & audio|Tidal|||tidal.com
deezer|Music & audio|Deezer|||deezer.com,dzcdn.net
apple_music|Music & audio|Apple Music|partial|Apple Music shares servers with the App Store, so only the main endpoints are blocked.|music.apple.com,applemusic.apple
steam|Gaming|Steam|||csgo.wmsj.cn,dl.steam.clngaa.com,dl.steam.ksyna.com,dota2.wmsj.cn,playartifact.com,s.team,st.dl.bscstorage.net,st.dl.eccdnx.com,st.dl.pinyuncloud.com,steambroadcast.akamaized.net,steam-api.com,steamcdn-a.akamaihd.net,steam-chat.com,steamchina.com,steamcommunity-a.akamaihd.net,steamcommunity.com,steamcontent.com,steamdeck.com,steamgames.com,steampipe.akamaized.net,steampipe.steamcontent.tnkjmec.com,steampowered.com,steampowered.com.8686c.com,steamserver.net,steamstore-a.akamaihd.net,steamstatic.com,steamstatic.com.8686c.com,steamusercontent-a.akamaihd.net,steamusercontent.com,steamuserimages-a.akamaihd.net,steamvideo-a.akamaihd.net,underlords.com,valvesoftware.com,wmsjsteam.com,xz.pphimalayanrt.com
epic_games|Gaming|Epic Games|||epicgames.com,easyanticheat.net,easy.ac,eac-cdn.com
ea_app_origin|Gaming|EA App / Origin|||ea.com,eamobile.com,easports.com,nearpolar.com,swtor.com,tnt-ea.com,cloudsync-prod.s3.amazonaws.com,origin-a.akamaihd.net,rtm.tnt-ea.com,ssl-lvlt.cdn.ea.com,accounts.ea.com,dawngate.com,eastore.com,lordofultima.com,origin.com,origin.tv,signin.ea.com
ubisoft_connect|Gaming|Ubisoft Connect|||ubi.com,ubisoft.com,ubisoftconnect.com,ubisoft.org
battle_net|Gaming|Battle.net|||battle.net,battlenet.com.cn,bnet.163.com,bnet.cn,blizzard.cn,blizzard.com,blizzardgames.cn,blz-contentstack.com,blzstatic.cn
playstation_network|Gaming|PlayStation Network|||gaikai.com,playstation-cloud.com,playstation-cloud.net,playstation.com,playstation.net,scea.com,sonyentertainmentnetwork.com,station.sony.com
xbox_live|Gaming|Xbox Live|||gamepass.com,xbox-global.ifs.windows.com,xbox-guide-public.rec.mp.microsoft.com,xbox.ipv6.microsoft.com,xboxab.com,xboxab.net,xboxlive.com,xboxservices.com
nintendo_network|Gaming|Nintendo Network|||nintendo.be,nintendo.co.jp,nintendo.com,nintendo.com.au,nintendo.co.uk,nintendo.de,nintendo.es,nintendo.eu,nintendo-europe.com,nintendo.fr,nintendo.it,nintendo.jp,nintendo.net,nintendo.nl,nintendo.pt,nintendoswitch.cn,nintendowifi.net
roblox|Gaming|Roblox|||blox.com,rbx.com,rbx.cn,rbxcdn.com,rbxcdn.net,rbxinfra.com,rbxinfra.net,roblox.cn,roblox.com,roblox.qq.com,robloxcdn.com,robloxdev.cn,rbxadder.com
minecraft|Gaming|Minecraft|||minecraft.net,minecraftservices.com,mojang.com,megasmp.gg,minecraft-services.net,cubecraft.net
fortnite|Gaming|Fortnite||Fortnite runs on Epic Games servers, so this also blocks the Epic Games launcher.|epicgames.com,easyanticheat.net,easy.ac,eac-cdn.com,fortnite.com
riot_games|Gaming|Riot Games|||dradis-prod.rdatasrv.net,pvp.net,rgpub.io,riotcdn.com,riotcdn.net,riotgames.com,leagueoflegends.co.kr,leagueoflegends.com,lol.riotgames.com,lolstatic.com,lolusercontent.com,playvalorant.com,valorant.scd.riotcdn.net,valorant.secure.dyn.riotcdn.net
gog|Gaming|GOG|||gog.com,gog-cdn-lumen.secure2.footprint.net,gog-statics.com,gogalaxy.com
itch_io|Gaming|itch.io|||itch.io,itch.zone
game_jolt|Gaming|Game Jolt|||gamejolt.com,gamejolt.net
kongregate|Gaming|Kongregate|||kongregate.com
miniclip|Gaming|Miniclip|||miniclip.com
poki|Gaming|Poki|||poki.com,poki.io
crazygames|Gaming|CrazyGames|||crazygames.com
tinder|Dating|Tinder|||gotinder.com,tinder.com,tindersparks.com
bumble|Dating|Bumble|||bumble.com,bumbcdn.com
badoo|Dating|Badoo|||badoo.com,badoocdn.com
grindr|Dating|Grindr|||grindr.com,grindr.mobi
plenty_of_fish|Dating|Plenty of Fish|||pof.com
hinge|Dating|Hinge|||hinge.co,hingeaws.net
okcupid|Dating|OkCupid|||okcupid.com,okccdn.com
match|Dating|Match|||match.com
wizz|Dating|Wizz|||wizzapp.com,getwizz.io,wizz.chat
yubo|Dating|Yubo|||yubo.live
meetme|Dating|MeetMe|||meetme.com
tagged|Dating|Tagged|||tagged.com
onlyfans|Adult content|OnlyFans|||onlyfans.com
pornhub|Adult content|Pornhub|||pornhub.com,pornhub.org,phncdn.com
xvideos|Adult content|XVideos|||xvideos.com,xvideos-cdn.com
xhamster|Adult content|XHamster|||xhamster.com,xhcdn.com
xnxx|Adult content|XNXX|||xnxx.com
redtube|Adult content|RedTube|||redtube.com,rdtcdn.com
youporn|Adult content|YouPorn|||youporn.com,ypncdn.com
chaturbate|Adult content|Chaturbate|||chaturbate.com,highwebmedia.com
stripchat|Adult content|Stripchat|||stripchat.com
livejasmin|Adult content|LiveJasmin|||livejasmin.com
fansly|Adult content|Fansly|||fansly.com
manyvids|Adult content|ManyVids|||manyvids.com
spankbang|Adult content|SpankBang|||spankbang.com
eporner|Adult content|Eporner|||eporner.com
motherless|Adult content|Motherless|||motherless.com
all_other_adult_sites|Adult content|All other adult sites|list:sb_porn|Turns on the StevenBlack adult content list (about 77,000 sites).|
amazon|Shopping|Amazon||Also stops Amazon apps and Alexa shopping.|a2z.com,a2z.org.cn,aboutamazon.cn,aboutamazon.co.uk,aboutamazon.com.au,aboutamazon.com,aboutamazon.de,aboutamazon.es,aboutamazon.eu,aboutamazon.fr,aboutamazon.in,aboutamazon.it,aboutamazon.jp,aboutamazon.pl,acmvalidations.com,acmvalidationsaws.com,aesworkshops.com,aiv-cdn.net,alexa.com,alexafund.cn,alexafund.com.cn,amaaozn.com,amazon-adsystem.com,amazon-fashions.com,amazon-jp-recruiting.com,amazon-lantern.com,amazon-launchpad.com,amazon.ae,amazon.ca,amazon.cn,amazon.co.jp,amazon.co.uk,amazon.com.au,amazon.com.be,amazon.com.br,amazon.com.mx,amazon.com.tr,amazon.com,amazon.de,amazon.es,amazon.fr,amazon.in,amazon.it,amazon.jobs,amazon.jp,amazon.nl,amazon.red,amazon.se,amazon.sg,amazonalexavoxcon.com,amazonauthorinsights.com,amazonaws-china.com,amazonaws.cn,amazonaws.co.uk,amazonaws.com.cn,amazonaws.tv,amazonbusiness.cn,amazonbusiness.com.cn,amazonbusiness.org,amazonbusinessblog.com,amazonchoice.cn,amazonchoice.com.cn,amazonchoices.cn,amazonchoices.com.cn,amazondevicesupport.com,amazonfctours.com,amazonianblog.com,amazonimages.com,amazoninspire.cn,amazoninspire.com.cn,amazonlaunchpad.cn,amazonlaunchpad.com.cn,amazonlaunchpad.com,amazonlending.com.cn,amazonliterarypartnership.com,amazonlumberyard.wang,amazonnow.cn,amazonnow.com.cn,amazonpay.com,amazonpay.in,amazonprimevideo.cn,amazonprimevideo.com.cn,amazonprimevideos.com,amazonsdi.com,amazonses.com,amazonstudiosguilds.com,amazontrust.com,amazonvideo.cc,amazonvideo.com,amazonvideodirect.com,amazonwebservices.com.cn,amazonworkdocs.cn,amazonworkdocs.com.cn,amazonworkdocs.com,amplifyapp.com,amplifyframework.com,amzn.asia,amzn.com,amzn.to,amznl.com,asfiovnxocqpcry.com.cn,assoc-amazon.cn,associates-amazon.com,audible.com,aws-border.cn,aws-icp-domain-manager.cn,aws-iot-hackathon.com,awsapps.cn,awsapps.com.cn,awsautopilot.com,awsautoscaling.com,awsbraket.com,awscommandlineinterface.com,awsedstart.com,awseducate.com,awseducate.net,awseducate.org,awsglobalaccelerator.com,awsloft-johannesburg.com,awsloft-stockholm.com,awssecworkshops.com,awsstatic.cn,awsstatic.com,awsthinkbox.com,awstrack.me,awstrust.com,boxofficemojo.com,cdkworkshop.com,cloudfront-cn.net,cloudfront-test.cn,cloudfront.cn,containersonaws.com,createspace.com,elasticbeanstalk.com,gameon-masters.com,gdansk-amazon.com,images-amazon.com,imdb.com,imdb.to,kindle.cn,kindle.co.jp,kindle.co.uk,kindle.com,kindle.de,kindle.es,kindle.fr,kindle.in,kindle.it,kindle.jp,kindleoasis.cn,kindleoasis.com.cn,kindleoasis.com,kindleoasis.info,kindleoasis.jp,kindleoasis.org,kindleoasis.us,kindleoasisnews.com,kindleproject.com,media-amazon.com,media-imdb.com,nwcdcloud.cn,nwcdcloud.com.cn,nwcddns.cn,nwcdinfosec.cn,prime-video.com,primeday.cn,primeday.com.cn,primeday.info,primevideo.cc,primevideo.com,primevideo.info,primevideo.org,primevideo.tv,route53.cn,sagemaker.com.cn,serving-sys.com,siege-amazon.com,ss2.us,ssl-images-amazon.com,thinkboxsoftware.com,ueberamazon.de,yamaxun.cn,yamaxun.com,z.cn
ebay|Shopping|eBay|||21centuryaccess.com,4ebaytraders.com,adcommerce.cn,adcommerce.tv,appforebay.cn,appsonebay.net,asebay.com,baazee.com,bidbay.com,bidorbuyindia.com,billpoint.com,billpoint.info,billpoint.tv,billpoint.us,billpointnewzealand.com,blogebay.com,bookclubcorner.com,builtfromebay.com,buyitnow.com,buyitnow.net,buyitnow.org,buyitnow.tv,buyitnowshop.net,cafr.ca,carebay.com,cargigileads.com,cebay.com,collective99.com,commerceos.com,connectcommerce.cn,connectcommerce.com.cn,connectcommerce.hk,connectcommerce.info,connectcommerce.tv,connectedcommerce.cn,connectedcommerce.com,connectedcommerce.tv,crececonebay.com,creditcardsbay.com,cyber-bay.cn,cyber-bay.com.cn,cyber-bay.info,cyber-bay.org,dba.dk,dealbay.com,dealtime.com,didce.com,douya.org,dreamtoplay.com,e-bay.com,e-bay.it,e-bay.net,eachpay.com,eachpay.net,ebahy.com,ebay-authenticate.net,ebay-confirm.com,ebay-course.com,ebay-cz.com,ebay-delivery.com,ebay-discoveries.com,ebay-fashion.com,ebay-inc.com,ebay-inc.net,ebay-inc.org,ebay-online.com,ebay-sales.com,ebay-stories.com,ebay-us.com,ebay-vacation.com,ebay.at,ebay.be,ebay.ca,ebay.ch,ebay.cn,ebay.co.nz,ebay.co.uk,ebay.co.ve,ebay.co.za,ebay.com,ebay.com.ar,ebay.com.au,ebay.com.cn,ebay.com.ec,ebay.com.hk,ebay.com.mt,ebay.com.my,ebay.com.ph,ebay.com.sg,ebay.de,ebay.es,ebay.fr,ebay.ie,ebay.in,ebay.it,ebay.jp,ebay.lt,ebay.mn,ebay.net.cn,ebay.nl,ebay.org,ebay.org.cn,ebay.ph,ebay.pk,ebay.pl,ebay.sg,ebay.us,ebay.vn,ebay.yn.cn,ebay.zj.cn,ebay25.com,ebay68.com,ebaya.com,ebayads.com,ebayads.net,ebayadvertising.cn,ebayadvertising.com,ebayanunsios.net,ebayauction.com,ebayaustralia.com,ebayauthenticate.com.cn,ebaybags.com,ebaybank.com,ebaybenefits.com,ebayboutique.com,ebayca.com,ebayca.org,ebaycafe.com,ebaycar.com,ebaycareers.com,ebaycbt.co.kr,ebaycdn.net,ebaychina.net,ebayclassifiedsgroup.com,ebayclassifieds.cn,ebayclassifieds.com,ebayclassifieds.com.cn,ebayclassifieds.info,ebayclassifieds.org,ebayclassifieds.tv,ebayclassifiedsgroup.info,ebayclassifiedsgroup.org,ebayclassifies.com,ebayclub.com,ebaycoins.com,ebaycom.com,ebaycommercenetwork.com,ebaycourse.com,ebayd.com,ebayde.com,ebaydesc.cn,ebaydesc.com.cn,ebaydlassifieds.com,ebaydns.cn,ebaydts.com,ebayedu.com,ebayeletro.com,ebayenterprise.cn,ebayenterprise.com,ebayenterprise.com.cn,ebayenterprise.info,ebayenterprise.net,ebayenterprise.tv,ebayetc.com,ebayexpress.sg,ebayfashion.com,ebayfashion.net,ebayforcharity.org,ebayforeclosure.org,ebayfrance.com,ebayglobalshipping.com,ebaygroup.com,ebayhabit.com,ebayheels.com,ebayhots.com,ebayimg.com,ebayinc.com,ebayinc.net,ebayinc.org,ebayincconnectedcommerce.net,ebayinkblog.com,ebayinternetsalestax.com,ebayit.com,ebayjewelry.com,ebayjob.com,ebayla.org,ebaylisting.com,ebaylocal.net,ebaylocationsdevacances.com,ebaymag.com,ebaymainstreet.com,ebaymall.com,ebaymarketplace.net,ebaymotors.ca,ebaymotors.cn,ebaymotors.com,ebaymotors.com.cn,ebaymotors.org,ebaymotorsblog.com,ebaynow.com,ebaynyc.com,ebayon.com,ebayon.net,ebayoncampus.com,ebayopen.com,ebayopensource.com,ebayopensource.net,ebaypakistan.net,ebaypark.com,ebayparts.com,ebaypedia.cn,ebaypedia.com.cn,ebayprivacycenter.com,ebayqq.com,ebayradio.com,ebayrtm.com,ebayseller.com,ebayshoesstore.com,ebayshop.com,ebayshop111.com,ebayshopping.cn,ebayshopping.com.cn,ebayshopping.org,ebaysocial.com,ebaysocial.ru,ebaysoho.com,ebaysohos.com,ebaystatic.cn,ebaystatic.com,ebaystore.com,ebaystore77.com,ebaystores.cn,ebaystyle.com,ebaysweden.com,ebayt.com,ebaytechblog.com,ebaytopratedseller.net,ebaytrading.com,ebaytradingassistant.com,ebaytv.org,ebayuae.net,ebayvakantiehuizen.com,ebayvalet.com,ebayvietnam.net,ebayworlds.com,ebayy.com,edisebay.com,eebay.com,epinions.com,eu-consumer-empowerment.com,expertmaker.com,fairmarket.com,fragrancebay.com,francemail.com,half.com,half.com.cn,half.tv,halfcanada.com,halfjapan.com,handbagsoutletebay.com,iebay.com,irribay.com,itsbetterwhenyouwinit.com,liketwice.com,liveauction.com,milofetch.com,musicbay.net,myconstructionworld.net,myebay.com,nebay.net,paisapay.cc,paisapay.info,paisapay.tv,premobay.com,privatemarketplaces.net,privatemarketplaces.us,prostores.cn,prostores.com,prostores.com.cn,rethink.net,shopibay.net,shoping.com,sourcingforebay.com.cn,sourcingforebay.net,sourcingforebay.tv,speybay.com,storesense.com,svpply.com,telebay.com,telesell.com,texttobuy.org,theebayshop.com,theopportunityproject.org,towerauction.com,vendu.com,weareebay.com,watch-ebay.org,wwwdecide.com,wwwebay.com,wwwebay.net,wwwwebay.com,xindelu.com,xn--3et96bj49ahpq.com,xn--4vq475g.com,xn--4vq477m.com,xn--7hv594h.com,xn--7hvy28f.cn,xn--hb4aw0g.com,xn--q41am8x.com,xn--qoq462m.com,xn--tkry91n.com,xn--ubt498knmf.com,xn--xsq421m.com,xn--xsq605n.com,xn--xsq959n.com,xn--yf1at58a.com,xxbay.com,yibei.org
aliexpress|Shopping|AliExpress|||ae-rus.net,ae-rus.ru,aliexpress.com,aliexpress.ru
temu|Shopping|Temu|||temu.com,kwcdn.com,temucdn.com
shein|Shopping|SHEIN|||shein.com,shein.co.uk,shein.se,sheinsz.ltwebstatic.com
wish|Shopping|Wish|||wish.com,contextlogic.com
etsy|Shopping|Etsy|||etsy.com,etsy.me,etsystatic.com
rakuten|Shopping|Rakuten|||rakuten.com,rakuten.co.jp
alibaba|Shopping|Alibaba|||alibaba.com,1688.com
tiktok_shop|Shopping|TikTok Shop|partial|TikTok Shop runs inside the TikTok app. Block TikTok to stop it fully.|shop.tiktok.com
bet365|Gambling|Bet365|||bet365.com,bet365.net,bet365.es,bet365.it,bet365.gr,bet365.dk,bet365.de,bet365.com.au
betfair|Gambling|Betfair|||betfair.com,betfair.es,betfair.se,betfair.ro,betfair.it,betfair.com.au
betano|Gambling|Betano|||betano.com,betano.de,betano.pt,betano.cz,betano.ng,betano.bg,betano.ca
betway|Gambling|Betway|||betway.com,betway.com.gh,betway.com.ng,betway.co.za,betway.de,betwaygroup.com,betway.it,betway.se,betway.be,betway.es,betway.bet.ar,vietnambetway88.com,betwaysatta.com,betway.mx,betway.pl,betway.fr
1xbet|Gambling|1xBet|partial|1xBet uses many changing mirror sites.|1xbet.com
stake|Gambling|Stake|||stake.com,stake.us
blaze|Gambling|Blaze|||blaze.com,blaze.bet,blazecareers.com,blaze.com.br
pokerstars|Gambling|PokerStars|||pokerstars.com,pokerstars.net,pokerstars.eu,pokerstars.uk
draftkings|Gambling|DraftKings|||draftkings.com
fanduel|Gambling|FanDuel|||fanduel.com
online_casinos_sports_betting|Gambling|Online casinos & sports betting|list:hz_gamblingmini|Turns on the HaGeZi gambling list (tens of thousands of casino and betting sites).|
nordvpn|VPN & proxy|NordVPN|partial|DNS blocking stops the app signing in and the website. A VPN that is already connected may keep working.|nordvpn.com,nordvpn.net,nordcdn.com
expressvpn|VPN & proxy|ExpressVPN|partial|DNS blocking stops the app signing in and the website. A VPN that is already connected may keep working.|expressvpn.com,expressapisv2.net
surfshark|VPN & proxy|Surfshark|partial|DNS blocking stops the app signing in and the website. A VPN that is already connected may keep working.|surfshark.com
proton_vpn|VPN & proxy|Proton VPN|partial|DNS blocking stops the app signing in and the website. A VPN that is already connected may keep working.|protonvpn.com,protonvpn.ch,vpn-api.proton.me
cyberghost|VPN & proxy|CyberGhost|partial|DNS blocking stops the app signing in and the website. A VPN that is already connected may keep working.|cyberghostvpn.com
ipvanish|VPN & proxy|IPVanish|partial|DNS blocking stops the app signing in and the website. A VPN that is already connected may keep working.|ipvanish.com
windscribe|VPN & proxy|Windscribe|partial|DNS blocking stops the app signing in and the website. A VPN that is already connected may keep working.|windscribe.com
tunnelbear|VPN & proxy|TunnelBear|partial|DNS blocking stops the app signing in and the website. A VPN that is already connected may keep working.|tunnelbear.com
psiphon|VPN & proxy|Psiphon|partial|Psiphon is built to get around blocking. Only its website is blocked.|psiphon.ca,psiphon3.com
tor|VPN & proxy|Tor|partial|Tor connects straight to its relays. Only the Tor website and downloads are blocked.|torproject.org
ultrasurf|VPN & proxy|Ultrasurf|partial|Ultrasurf is built to get around blocking. Only its website is blocked.|ultrasurf.us
opera_vpn|VPN & proxy|Opera VPN|partial|Blocks Opera browser's built-in VPN servers.|sec-tunnel.com
cloudflare_warp|VPN & proxy|Cloudflare WARP|partial|DNS blocking stops the app signing in and the website. A VPN that is already connected may keep working.|cloudflareclient.com
bittorrent|File sharing|BitTorrent|partial|Torrent transfers go directly between computers. Only the app website and updates are blocked.|bittorrent.com
utorrent|File sharing|uTorrent|partial|Torrent transfers go directly between computers. Only the app website and updates are blocked.|utorrent.com
qbittorrent|File sharing|qBittorrent|partial|Torrent transfers go directly between computers. Only the app website and updates are blocked.|qbittorrent.org
mega|File sharing|MEGA|||mega.nz,mega.io,mega.co.nz
mediafire|File sharing|MediaFire|||mediafire.com
4shared|File sharing|4shared|||4shared.com
wetransfer|File sharing|WeTransfer|||wetransfer.com,we.tl,wetransfer.net
DIVUI_SVC_EOF
cat > "$DIR/oui.txt" <<'DIVUI_OUI_EOF'
#0 Apple
#1 Samsung
#2 Huawei
#3 Xiaomi
#4 Google
#5 Amazon
#6 Sony
#7 LG
#8 TP-Link
#9 Intel
#10 Raspberry Pi
#11 Microsoft
#12 Nintendo
#13 OnePlus
#14 Oppo
#15 Vivo
#16 Realme
#17 Motorola
#18 Lenovo
#19 Dell
#20 HP
#21 Asus
#22 Netgear
#23 D-Link
#24 Espressif (smart device)
#25 Tuya (smart device)
#26 Roku
#27 Hisense
#28 TCL
#29 Philips
#30 Sonos
#31 Ring
#32 Ezviz/Hikvision camera
#33 Dahua camera
#34 Canon printer
#35 Epson printer
#36 Brother printer
#37 Xbox/Microsoft
#38 Nokia
#39 ZTE
#40 Fitbit
#41 Garmin
#42 Belkin
#43 Ubiquiti
#44 Synology
#45 Murata (phone/IoT Wi-Fi)
#46 AzureWave (laptop Wi-Fi)
#47 Liteon (laptop Wi-Fi)
#48 Realtek
#49 MediaTek
#50 Qualcomm
#51 Broadcom
#52 Hon Hai/Foxconn
#53 Amlogic (TV box)
#54 Panasonic
#55 Sharp
#56 Toshiba
#57 Bose
#58 JBL/Harman
#59 Withings
#60 Nest
#61 Wyze
#62 Arlo
#63 Meta/Oculus
#64 Valve
#65 Peloton
#66 Shenzhen (generic device)
000039 56
000048 35
000085 34
000095 6
0000F0 1
00014A 6
0001E6 20
0001E7 20
00026C 29
000278 1
0002A5 20
0002E3 47
0002EE 38
000393 0
0003FF 11
00041F 6
00043C 30
00047D 17
0004EA 20
000502 0
00054E 29
00054F 41
00055D 23
0005B5 51
0005C9 7
000600 56
00061B 18
00065B 19
0007AB 1
000802 20
00080D 56
000874 19
000883 20
0008C6 29
0008C7 20
0008FB 30
000918 1
00095B 22
00095C 29
0009BF 12
0009FB 29
000A00 49
000A27 0
000A28 17
000A40 58
000A57 20
000A95 0
000AD9 6
000AEB 8
000AF7 51
000B7F 31
000B86 20
000BCD 20
000BDB 19
000BE1 38
000C6E 21
000C8A 57
000CE7 49
000D3A 11
000D4B 26
000D56 19
000D88 23
000D93 0
000D9D 20
000DAE 1
000DB6 51
000DE5 1
000E07 6
000E58 30
000E6D 45
000E7B 56
000E7F 20
000EA6 21
000EB3 20
000EC7 17
000EED 38
000F12 54
000F1F 19
000F20 20
000F3D 23
000F61 20
000FB5 22
000FBB 38
000FD7 58
000FDE 6
001018 51
001083 20
0010B3 38
0010E3 20
0010FA 0
00110A 20
001124 0
00112F 21
001132 44
001143 19
001150 42
001185 20
001195 23
00119F 38
0011D8 21
00123F 19
001247 1
00125A 11
001262 38
001267 54
001279 20
0012EE 6
0012F0 9
0012FB 1
0012FE 18
001302 9
001315 6
001320 9
001321 20
001346 23
001370 38
001372 19
001377 1
0013A9 6
0013CE 9
0013D4 21
0013E0 45
0013E8 9
0013FD 38
001422 19
001438 20
001451 0
00146C 22
001478 8
001492 47
0014A4 52
0014A7 38
0014C2 20
001500 9
001517 9
00152A 38
00155D 11
001560 20
00156D 43
001599 1
0015A0 38
0015AF 46
0015B7 56
0015B9 1
0015C1 6
0015C5 19
0015DE 38
0015E9 23
0015EB 39
0015F2 21
001620 6
001632 1
001635 20
001644 47
00164E 38
001656 12
00165A 58
00166B 1
00166C 1
00166F 9
001676 9
0016B8 6
0016BC 38
0016CB 0
0016CE 52
0016CF 52
0016DB 1
0016EA 9
0016EB 9
001708 20
001731 21
00173F 42
00174B 38
00175C 55
001788 29
00179A 23
0017A4 20
0017AB 12
0017B0 38
0017C9 1
0017D5 1
0017F2 0
0017FA 11
00180F 38
001813 6
001842 38
00184D 22
001871 20
001882 2
001885 17
00188B 19
00188D 38
0018AF 1
0018C5 38
0018DE 9
0018F3 21
0018FE 20
00191D 12
00192D 38
00194F 38
001950 58
00195B 23
001963 6
001979 38
00197D 52
00197E 52
001987 54
00198F 38
0019B7 38
0019B9 19
0019BB 20
0019C5 6
0019C6 39
0019D1 9
0019D2 9
0019E0 8
0019E3 0
0019EE 62
0019FD 12
001A11 4
001A16 38
001A1E 20
001A4B 20
001A75 6
001A80 6
001A89 38
001A8A 1
001A92 21
001A95 27
001AA0 19
001ADC 38
001AE9 12
001B11 23
001B21 9
001B2F 22
001B33 38
001B59 6
001B63 0
001B77 9
001B78 20
001B7A 12
001B98 1
001BA9 36
001BAF 38
001BD3 54
001BE9 51
001BEA 12
001BEE 38
001BFC 21
001C23 19
001C25 52
001C26 52
001C35 38
001C43 1
001C50 28
001C62 7
001C7E 56
001C9A 38
001CA4 6
001CB3 0
001CBE 12
001CBF 9
001CC0 9
001CC4 20
001CD4 38
001CD6 38
001CD7 58
001CDF 42
001CEE 55
001CF0 23
001D09 19
001D0D 6
001D0F 8
001D25 1
001D28 6
001D3B 38
001D4F 0
001D60 21
001D6E 38
001D98 38
001DBA 6
001DBC 12
001DD8 11
001DD9 52
001DE0 9
001DE1 9
001DE9 38
001DF6 1
001DFD 38
001E0B 20
001E10 2
001E2A 22
001E35 12
001E3A 38
001E3B 38
001E45 6
001E4C 52
001E4F 19
001E52 0
001E58 23
001E64 9
001E65 9
001E67 9
001E73 39
001E75 7
001E7D 1
001E8C 21
001E8F 34
001EA3 38
001EA4 38
001EA9 12
001EB2 7
001EC2 0
001EC9 19
001ECF 29
001EDC 6
001EE1 1
001EE2 1
001F00 38
001F01 38
001F29 20
001F32 12
001F33 22
001F3A 52
001F3B 9
001F3C 9
001F5B 0
001F5C 38
001F5D 38
001F6B 7
001F92 17
001FA7 6
001FC5 12
001FC6 21
001FCC 1
001FCD 1
001FDE 38
001FDF 38
001FE1 52
001FE2 52
001FE3 7
001FE4 6
001FF3 0
002075 17
0020D9 54
002108 38
002109 38
002119 1
002127 8
002147 12
00214C 1
00215A 20
00215C 9
00215D 9
00216A 9
00216B 9
002170 19
002191 23
00219B 19
00219E 6
0021AA 38
0021AB 38
0021BD 12
0021D1 1
0021D2 1
0021E8 45
0021E9 0
0021FB 7
0021FC 38
0021FE 38
002215 21
002219 19
00223F 22
002241 0
002243 46
002248 11
00224C 12
00225F 47
002264 20
002265 38
002266 38
002268 52
002269 52
002275 42
002293 39
002298 6
0022A1 2
0022A6 6
0022A9 7
0022AA 12
0022B0 23
0022D7 12
0022DE 14
0022F3 55
0022FA 9
0022FB 9
0022FC 38
0022FD 38
002303 47
002312 0
002314 9
002315 9
002318 56
002331 12
002332 0
002339 1
00233A 1
002345 6
00234D 52
00234E 52
002354 21
00236C 0
00237D 20
002399 1
0023AE 19
0023B4 38
0023C2 1
0023CC 12
0023CD 8
0023D6 1
0023D7 1
0023DF 0
0023F1 6
002401 23
002403 38
002404 38
00241E 12
002423 46
00242B 52
00242C 52
002436 0
002437 17
002444 12
002454 1
00246C 20
00247C 38
00247D 38
002481 20
002483 7
00248C 21
00248D 6
002490 1
002491 1
002492 17
0024B2 22
0024BE 6
0024D6 9
0024D7 9
0024E4 59
0024E8 19
0024E9 1
0024EF 6
0024F3 12
002500 0
002512 39
00251B 29
002538 1
002547 38
002548 38
00254B 0
002556 52
002564 19
002566 1
002567 1
002568 2
002586 8
00259E 2
0025A0 12
0025AE 11
0025B3 20
0025BC 0
0025CF 38
0025D0 38
0025D3 46
0025E5 7
0025E7 6
002608 0
002618 21
002637 1
00264A 0
002655 20
002659 12
00265A 23
00265C 52
00265D 1
00265E 52
00265F 1
002668 38
002669 38
0026AB 35
0026B0 0
0026B9 19
0026BB 0
0026C6 9
0026C7 9
0026CC 38
0026E2 7
0026E8 45
0026ED 39
0026F2 22
002709 12
00270E 9
002710 9
002719 8
002722 43
0028F8 9
002B70 1
002EC7 2
003065 0
00306E 20
0030BD 42
0030C1 20
003126 38
003192 8
0034DA 7
0034FE 2
00376D 45
003DE1 2
003DE8 7
003EE1 0
004043 38
004238 9
00464B 2
004A77 39
004E01 19
004E35 20
004F1A 2
005009 29
005040 54
005081 45
00508B 20
0050A1 62
0050BA 23
0050E4 0
0050F2 11
0051ED 7
00566D 2
0056CD 0
0057C1 7
005907 18
005A13 2
005B94 0
005F67 8
005FBF 56
006057 45
00605D 64
0060B0 20
0060EA 53
006151 2
006171 0
00620B 51
006619 2
00664B 2
00682B 2
0068EB 20
006B6F 2
006D52 0
006F64 1
007147 5
0071CC 52
007204 1
0073E0 1
0077E4 38
007839 38
007C2D 1
007D60 0
00805F 20
008077 36
0080A0 20
0080C8 23
0080F0 54
00812A 0
008701 1
008865 0
008A55 2
008A76 0
008EF2 22
009020 29
00903E 29
00919E 9
0092A5 7
009337 9
0094EC 2
00991D 2
009ACD 2
009C02 20
009CC0 15
009D6B 45
009EC8 3
00A040 0
00A0BF 17
00A0C6 50
00A0CC 47
00A45F 2
00A554 9
00AA70 7
00AD24 23
00ADD5 2
00AEFA 45
00B0D0 19
00B362 0
00B5D0 1
00B8B6 17
00BB1C 2
00BB3A 5
00BB60 9
00BBC1 34
00BD3A 38
00BE3B 2
00BE43 19
00BF61 1
00C04F 19
00C08F 54
00C2C6 9
00C30A 3
00C3F4 1
00C585 0
00C610 0
00CAE0 14
00CDFE 0
00D060 54
00D0DE 29
00D0F6 38
00D49E 9
00D76D 9
00D8A2 2
00D9D1 6
00DB70 0
00DBDF 9
00E003 38
00E00C 17
00E018 21
00E04C 48
00E064 1
00E091 7
00E0F2 62
00E0FC 2
00E18C 9
00E3B2 1
00E406 2
00E421 6
00E7E3 39
00E93A 46
00EB2D 6
00EC0A 3
00F361 5
00F39F 0
00F46F 1
00F48D 47
00F4B9 0
00F620 4
00F76F 0
00F7AD 2
00F81C 2
00F952 2
00FA21 1
00FC8B 5
00FD45 20
04021F 2
040312 32
0403D6 12
0404B8 54
040973 20
040CCE 0
040E3C 20
04106B 3
041471 2
041552 0
04180F 1
041892 2
0418D6 43
041B6D 7
041BBA 1
041DC7 39
041E64 0
042084 39
04209A 54
0425C5 2
0425F0 38
042665 0
042728 11
042758 2
04292E 1
043201 51
04331F 2
043389 2
0433C2 9
0434F6 17
04421A 21
044665 45
04489A 0
04495D 2
044A6C 2
044BED 0
044EAF 7
044F4C 2
0452C7 57
0452F3 0
045453 0
0456E5 9
045A95 38
045D4B 6
0463D0 2
046865 0
0469F8 0
046C59 9
046ECB 39
047295 0
047503 2
047970 2
047975 2
047A0B 3
047AAE 2
04885F 2
048C16 2
048C9A 2
049226 21
049573 39
0499B9 0
0499BB 0
049D05 0
049FCA 2
04A151 22
04A526 38
04A81C 2
04A82A 38
04B0E7 2
04B167 3
04B1A1 1
04B429 1
04B9E3 1
04BA1C 2
04BA8D 1
04BAD6 23
04BC6D 0
04BD70 2
04BD88 20
04BDBF 1
04BF1B 19
04C06F 2
04C1D8 2
04C241 38
04C461 45
04C807 3
04CAED 2
04CCBC 2
04CF4B 9
04CF8C 3
04D13A 3
04D395 17
04D3B0 9
04D3B5 2
04D3CF 0
04D4C4 21
04D6AA 1
04D9C8 52
04D9F5 21
04DB56 0
04E4B6 1
04E536 0
04E598 3
04E795 2
04E8B9 9
04EA56 9
04ECD8 9
04ED33 9
04F03E 2
04F13E 0
04F169 2
04F352 2
04F778 6
04F7E4 0
04F938 2
04F9F8 8
04FE31 1
04FE8D 2
04FF08 2
080007 0
080009 20
08001F 55
080023 54
080046 6
08006F 29
080205 2
08028E 22
080581 26
0808C2 1
081196 9
0812A5 5
08152F 1
08181A 39
0819A6 2
081AFD 2
081C6E 3
081F71 8
0821EF 1
0823B2 15
0823C6 2
082525 3
082573 0
08276B 2
082CB6 0
082E36 2
082E5F 20
082FE9 2
08318B 2
0831A4 2
0836C9 22
08373D 1
0838E6 17
083A8D 24
083AF2 24
083D88 1
083E8E 52
083FBC 39
084473 39
08474C 38
0847D0 38
084ACF 14
084F0A 2
085104 2
085411 32
085700 8
0857FB 5
085A11 23
085BD6 9
085C1B 2
08606E 21
086083 39
086266 21
086361 2
086518 0
086698 0
08674E 27
086AC5 9
086AE5 5
086D41 0
086E9C 2
087045 0
087073 2
087190 9
087402 0
087808 1
08798C 2
087A4C 2
087C39 5
087F98 15
08849D 5
08863B 42
0887C7 0
088C2C 1
088E90 9
088EDC 0
089115 5
0891A3 5
089204 19
089356 2
089542 0
089734 20
089AC7 39
089BB9 38
089C86 38
089DF4 9
089E08 4
089E84 2
08A189 32
08A5DF 1
08A6BC 5
08A842 2
08A95A 46
08AA55 17
08AA89 39
08AED6 1
08B3AF 15
08B4B1 4
08B61F 24
08B738 47
08BA5F 27
08BD43 22
08BFA0 1
08BFB8 21
08C021 2
08C06C 2
08C224 5
08C3B3 28
08C5E1 1
08C729 0
08CC27 17
08CC81 32
08D0B7 27
08D1F9 24
08D23E 9
08D40C 9
08D42B 1
08D46A 7
08DF1F 57
08E021 2
08E63B 39
08E689 0
08E7E5 2
08E84F 2
08EBF6 2
08ECA9 1
08EDB9 52
08EDED 33
08EE8B 1
08F1EA 20
08F458 2
08F4AB 0
08F606 39
08F69C 0
08F8BC 0
08F9E0 24
08FA28 2
08FA79 15
08FC88 1
08FD0E 1
08FF44 0
0C014B 39
0C02BD 1
0C0E76 23
0C1262 39
0C1420 1
0C1539 0
0C1773 2
0C184E 2
0C19F8 0
0C1DAF 3
0C20D3 15
0C238D 2
0C29EF 19
0C2C54 2
0C2E57 2
0C2FB0 1
0C3021 0
0C31DC 2
0C3526 11
0C354F 38
0C3747 39
0C37DC 2
0C3B50 0
0C3E9F 0
0C413E 11
0C41E9 2
0C43F9 5
0C45BA 2
0C47C9 5
0C4885 7
0C4B48 38
0C4B54 8
0C4DE9 0
0C4F9B 2
0C5101 0
0C517E 0
0C53B7 0
0C5415 9
0C54B9 38
0C6046 15
0C6076 52
0C659A 54
0C6743 2
0C6AC4 0
0C7043 6
0C704A 2
0C715D 1
0C722C 8
0C72D9 39
0C74C2 0
0C75D2 32
0C771A 0
0C7A15 9
0C7C28 38
0C8063 8
0C8268 8
0C8306 2
0C839A 2
0C8408 2
0C84DC 52
0C8910 1
0C8B95 24
0C8BFD 9
0C8DCA 1
0C8FFF 2
0C9043 16
0C9192 9
0C938F 14
0C96BF 2
0C975F 20
0C9838 3
0C9A3C 9
0C9D92 21
0CA8A7 1
0CB319 1
0CB527 2
0CB6D2 23
0CB789 2
0CB815 24
0CB983 2
0CBC9F 0
0CBD75 14
0CBEF1 2
0CC413 4
0CC66A 38
0CC6CC 2
0CC6FD 3
0CCB85 17
0CD292 9
0CD6BD 2
0CD746 0
0CDBEA 0
0CDC7E 24
0CDC91 5
0CDD24 9
0CDDEF 38
0CDFA4 1
0CE0DC 1
0CE441 0
0CE4A0 2
0CE5B5 2
0CE725 11
0CEC8D 17
0CEE99 5
0CEEE6 52
0CF346 3
0CFC18 2
0CFE45 6
100020 0
100177 2
1002B5 9
1005E1 38
10061C 24
1007B6 1
1008B1 52
1009F9 5
100BA9 9
100C6B 22
100D7F 22
101081 39
1012D0 39
1012FB 32
101B54 2
101C0C 0
101DC0 1
101F74 20
102407 2
1027F5 8
102959 0
1029AB 1
102AB3 3
102B41 1
102E00 9
102F6B 11
103025 0
103047 1
10321D 2
10322C 45
10327E 2
103917 1
10394E 27
103B59 1
103C59 39
103D1C 9
103F44 3
1040F3 0
10417F 0
104400 2
104738 38
104780 2
104A7D 9
104E89 41
104F58 20
104FA8 6
105107 9
105172 2
10521C 24
105932 26
105A17 25
105DDC 2
105FAD 9
10604B 20
1062E5 20
1062EB 23
1063C8 47
106530 19
106838 46
10683F 7
107100 2
1071FA 14
10746F 17
1077B1 1
107B44 21
107BCE 38
107C61 21
107D1A 19
1082D7 16
1089FB 1
108A7B 38
108EE0 1
108FFE 2
1091A8 24
1091D1 9
109266 1
1093E9 0
1094BB 0
109693 5
1097BD 24
109826 38
109836 19
1098C3 45
109ADD 0
109D7A 2
109F41 0
10A2D3 0
10A4DA 2
10A51D 9
10A5D0 45
10AE60 5
10B1F8 2
10B588 0
10B9C4 0
10BC97 15
10BD3A 0
10BEF5 23
10BF48 21
10BF67 5
10C172 2
10C37B 21
10C3AB 2
10C595 18
10C61F 2
10C6FC 41
10CE02 5
10CEE9 0
10CF0F 0
10D0AB 39
10D38A 1
10D542 1
10D561 25
10DA43 22
10DA49 2
10DDB1 0
10E2C9 0
10E4C2 1
10E7C6 20
10E878 38
10E953 2
10EC81 1
10F005 9
10F1F2 7
10F605 16
10F60A 9
10F681 15
10F96F 7
10F9EE 38
10FC33 2
10FEED 8
14007D 39
140152 1
1402EC 20
1409B4 39
1409DC 2
140AC5 5
140F42 38
14109F 0
14130B 41
141333 46
1413FB 2
141877 19
1418C3 9
141A97 0
141AA3 17
141F78 1
14205E 0
14223B 4
14230A 2
1423F2 51
142876 0
142B2F 24
142D27 52
142D4D 0
143004 2
1430C6 17
1432D1 1
143605 38
1436C6 18
143B51 2
143CC3 2
143E60 38
143EBF 39
143FA6 6
144658 2
14472D 14
144920 2
1449D4 3
1449E0 1
144F8A 9
145051 55
145120 2
145594 2
1455B9 38
14563A 2
14568E 1
14579F 2
1458D0 20
1459C0 22
145A05 0
145AFC 47
145E69 14
145F94 2
146080 39
1460CB 0
1461A4 2
14656A 2
146B9A 39
14755B 9
147590 8
147740 2
147BAC 38
147DC5 45
147DDA 0
147F67 7
147FCE 0
148509 0
14857F 9
148692 8
14876A 0
1488E6 0
1489CB 2
1489FD 1
148C4A 2
148F21 41
148FC6 0
149138 5
149182 42
14946C 0
1495CE 0
1496E5 1
149877 0
14993E 3
1499E2 0
149A10 11
149BF3 14
149D09 2
149D99 0
149ECF 19
149F3C 1
149FE8 18
14A0F8 2
14A32F 2
14A364 1
14A3B4 2
14A51A 2
14A78B 33
14AB02 2
14ABC5 9
14ABEC 20
14B31F 19
14B484 1
14B968 2
14BB6E 1
14BD61 0
14C126 38
14C14E 4
14C213 0
14C697 14
14C88B 0
14C913 7
14CA56 39
14CB19 20
14CB65 11
14CC20 8
14CF92 8
14D00D 0
14D11F 2
14D169 2
14D19E 0
14D424 46
14D64D 23
14D864 8
14DAB9 2
14DAE9 21
14DD9C 15
14DDA9 21
14DE39 2
14E01D 1
14E6E4 8
14EB08 2
14EBB6 8
14F287 0
14F42A 1
14F65A 3
14F6D8 9
14FB70 2
14FEB5 19
18002D 6
1800DB 40
1801F1 3
18022D 2
1802AE 15
180373 19
180CAC 34
180F76 23
18132D 39
181456 38
1814AE 38
1816C9 1
1819D6 1
181DEA 9
181EB0 1
182032 0
182195 1
18227E 1
182649 9
182654 1
182666 1
182A57 2
182A7B 12
18300C 27
1831BF 21
183451 0
183A2D 1
183CB7 2
183D5E 2
183DA2 9
183EEF 0
183F47 1
183F70 0
1844E6 39
184617 1
1848BE 5
1848CA 45
184A53 0
184E16 1
184ECB 1
184F32 52
185345 38
1854CF 1
1855E3 0
185644 2
185680 9
1856C3 0
185936 3
185A58 19
185B00 38
185BB3 1
185E0B 39
185E0F 9
186024 20
186472 20
186590 0
1866DA 19
1867B0 1
18686A 39
1868CB 32
1869D4 1
1869D8 25
18703B 2
18742E 5
1879FD 39
187A3B 20
187EB9 0
187F88 31
188025 32
18810E 0
188331 1
1886AC 38
188740 3
18895B 1
188B0E 24
189341 9
189E2C 2
189EFC 0
18A6F7 8
18A905 20
18A99B 19
18AA0F 2
18AB1D 1
18AF61 0
18AF8F 0
18B430 60
18BB1C 2
18BB41 2
18BFB3 1
18C007 2
18C086 51
18C300 38
18C58A 2
18CAA7 39
18CC18 9
18CE94 1
18CF24 2
18CF5E 47
18D0C5 14
18D276 2
18D6C7 8
18D6DD 2
18D717 14
18D98F 2
18DBF2 19
18DE50 25
18DED7 2
18E215 38
18E29F 15
18E2C2 1
18E777 15
18E7B0 0
18E7F4 0
18E829 43
18E91D 2
18EE69 0
18F0E4 3
18F1D8 0
18F22C 8
18F46A 52
18F643 0
18FAB7 0
18FB7B 19
18FE34 24
18FF0F 9
1C0219 14
1C08C1 7
1C0D7D 0
1C12B0 5
1C1386 2
1C151F 2
1C1AC0 0
1C1ADF 11
1C1BB5 9
1C1D67 2
1C1FF1 2
1C20DB 2
1C232C 1
1C2704 39
1C28AF 20
1C2A8B 38
1C2AB0 3
1C36BB 0
1C3ADE 1
1C3BF3 8
1C3CD4 2
1C3D2F 2
1C3E84 52
1C4024 19
1C427D 14
1C4363 2
1C4419 8
1C4586 12
1C472F 2
1C48CE 14
1C4BD6 46
1C4D66 5
1C4D70 9
1C53F9 4
1C56FE 17
1C57DC 0
1C599B 2
1C5A3E 1
1C5A6B 29
1C5CF2 0
1C5F2B 23
1C61B4 8
1C62B8 1
1C659D 47
1C666D 52
1C66AA 1
1C674A 39
1C6758 2
1C6A76 0
1C7022 45
1C7125 0
1C721D 19
1C73E2 2
1C76F2 1
1C77F6 14
1C7A43 15
1C7ACF 15
1C7B21 6
1C7B23 27
1C7EE5 23
1C7F2C 2
1C8682 0
1C869A 1
1C872C 21
1C8BEF 3
1C8E5C 2
1C90FF 25
1C9148 0
1C9180 0
1C93C4 5
1C98EC 20
1C994C 45
1C9957 9
1C9DC2 24
1C9E46 0
1CA0B8 52
1CA410 53
1CA681 2
1CABA7 0
1CAECB 2
1CAF05 1
1CAF4A 1
1CAFF7 23
1CB3C9 0
1CB72C 21
1CB796 2
1CBDB9 23
1CC10C 9
1CC1DE 20
1CC3EB 14
1CC992 2
1CCCD6 3
1CCE51 46
1CD107 16
1CDA27 15
1CDDEA 14
1CE209 0
1CE504 2
1CE57F 1
1CE61D 1
1CE62B 0
1CE639 2
1CE6AD 2
1CEA1B 38
1CF29A 4
1CF42B 2
1CF8D0 1
1CFA68 8
1CFE2B 5
2002AF 45
20040F 19
200484 0
2004F3 2
200889 39
2008ED 2
200B74 46
200BC7 2
200BCF 12
200CC8 22
200E2B 0
20108A 39
2013E0 1
201582 0
2015DE 1
201642 11
2016B9 9
2016D8 47
201742 7
201A94 0
201C3A 12
201E88 9
201F3B 4
2021A5 7
202351 8
20283E 2
202BC1 2
202D07 1
20311C 15
20326C 1
2032C6 0
2034FB 3
203626 8
2037A5 0
203A43 9
203AEB 39
203B69 15
203CAE 0
203DB2 2
203DBD 7
204747 19
2047DA 3
204C03 20
204E7F 22
204EF6 46
205383 2
205476 6
2054FA 2
205531 1
205A1D 39
205D47 15
205E64 2
205E97 38
205EF7 1
206274 11
206432 1
2064CB 14
20658E 2
20677C 20
20689D 47
206980 0
206BE7 8
206BF4 2
206E9C 1
2072A9 3
207454 15
20768F 0
207693 18
207852 38
2078CD 0
2078F0 0
207918 9
207D74 0
20826A 14
2082C0 3
2087EC 2
208810 19
208986 39
208C86 2
2091DF 0
209BCD 0
209CB4 20
20A171 5
20A2E4 0
20A5CB 0
20A60C 3
20A680 2
20A6CD 20
20A766 2
20A99B 11
20AB37 0
20AB48 2
20B780 56
20B868 17
20BBBC 32
20C19B 9
20C6EB 54
20C9D0 0
20CD6E 16
20CF30 21
20D390 1
20D5BF 1
20D607 38
20DA22 2
20DBAB 1
20DCE6 8
20DCFD 2
20DE1E 38
20DF73 2
20DFB9 4
20E09C 38
20E2A8 0
20E46F 15
20E52A 22
20E874 0
20E882 39
20EE28 0
20EFBD 26
20F17C 2
20F3A3 2
20F44F 38
20F478 3
20F77C 15
20FA85 0
20FE00 5
2400BA 2
24016F 2
240588 4
2406AA 14
240935 1
240995 2
240A64 46
240AC4 24
240F9B 32
241145 3
241153 1
241551 2
24166D 2
24181D 1
241AE6 2
241B7A 0
241EEB 0
241FA0 2
242124 38
2421AB 6
242361 15
24240E 0
2424B7 1
242642 55
2426D6 2
2428FD 32
242934 4
242E02 2
242FD0 8
242FFA 56
2430F8 2
243154 2
243184 55
2432AE 32
243FAA 2
24418C 9
244427 2
24456B 2
2446C8 17
2446E4 2
244845 32
244B03 1
244B81 1
244BF1 2
244BFE 21
244C07 2
244CAB 24
244CE3 5
24526A 33
24586E 39
24587C 24
245A4C 43
245A5F 8
245AB5 1
245BA7 0
245BF0 47
245CC5 2
245E48 0
245F9F 2
2462AB 24
2462CE 20
24649F 2
2468B0 1
246968 8
2469A5 2
246C60 2
246E96 19
246F28 24
246F8C 2
247152 19
24753A 14
2475FC 39
247703 9
247823 54
2479F3 14
247E51 39
247F3C 2
2481C7 2
2491BB 2
24920E 1
24952F 4
249745 2
249EAB 2
24A074 0
24A160 24
24A2E1 0
24A43C 43
24A487 2
24A52C 2
24A65E 39
24A799 2
24A87D 54
24AB81 0
24B105 32
24B2DE 24
24B339 0
24B6FD 19
24BCF8 2
24BE05 20
24C42F 29
24C44A 39
24C613 1
24C696 1
24CD8D 45
24CE33 5
24CF24 3
24D0DF 0
24D337 3
24D3F2 39
24D7EB 24
24DA33 2
24DA9B 17
24DBAC 2
24DBED 1
24DCC3 24
24DEC6 20
24DF6A 2
24E271 27
24E29D 2
24E314 0
24E50F 4
24E5AA 29
24E853 7
24E9CA 2
24EBED 2
24EE9A 9
24F094 0
24F0D3 1
24F27F 20
24F5A2 42
24F5AA 1
24F603 2
24F677 0
24FB65 2
24FCE5 1
24FD52 47
2800AF 19
28011C 39
28022E 0
280244 0
2802D8 1
280B5C 0
280DFC 6
280FEB 7
28107B 23
2811A5 57
2811A8 9
2811EC 2
281293 2
28167F 3
2816A8 11
2816AD 9
281709 2
281878 11
281DFB 2
28221E 2
2827BF 1
282B96 2
282CB2 8
282D7F 0
283152 2
283166 15
2831F8 2
283334 2
2834FF 0
283737 0
28395E 1
283B82 23
283CE4 2
283DC2 1
283F69 6
2841C6 2
2841EC 2
2847AA 38
2848E7 2
284E44 2
28534E 2
285471 2
28565A 52
2856C1 58
2857BE 32
285AEB 0
285FDB 2
2864B0 2
2866E3 46
2868D2 2
286AB8 0
286ABA 0
286B35 9
286C07 3
286ED4 2
286FB9 38
28704E 43
2873F6 5
2874F5 38
287777 39
2877F1 0
287B09 39
287FCF 9
288023 20
288088 22
28808A 2
288335 1
2883C9 0
2884FA 55
2887BA 8
288CB8 39
288EEC 0
288FF6 0
28924A 20
289401 22
28987B 1
289E97 2
28A02B 0
28A06B 9
28A53F 15
28A6DB 2
28AF42 1
28B2BD 9
28B448 2
28BAB5 1
28BD89 4
28BE43 15
28C13C 52
28C1A0 0
28C21F 1
28C2DD 46
28C538 0
28C5D2 9
28C63F 9
28C68E 22
28C709 0
28C87C 39
28CC01 1
28CDC1 10
28CF51 12
28CFDA 0
28CFE9 0
28D043 46
28D0EA 9
28D127 3
28D1AF 38
28D3EA 2
28DE65 20
28DEA8 39
28DEE5 2
28DFEB 9
28E02C 0
28E14C 0
28E31F 3
28E347 47
28E34E 2
28E5B0 2
28E6A9 1
28E7CF 0
28EA0B 11
28EA2D 0
28EC95 0
28ED6A 0
28EE52 8
28EF01 5
28F033 0
28F076 0
28F10E 19
28FAA0 15
28FBAE 2
28FF3C 0
28FF3E 39
28FFB2 56
2C0786 2
2C08B4 2
2C0BAB 2
2C0DA7 9
2C0E3D 1
2C10C1 12
2C15BF 1
2C15D9 2
2C1809 0
2C1A01 2
2C1F23 0
2C200B 0
2C2080 2
2C233A 20
2C2617 63
2C26C5 39
2C2768 2
2C27D7 20
2C2997 11
2C2BF9 7
2C3033 22
2C326A 0
2C3358 9
2C3361 0
2C337A 52
2C3A91 2
2C3AE8 24
2C3B70 46
2C4053 1
2C4138 20
2C41A1 57
2C4401 1
2C44FD 20
2C4881 15
2C4CC6 45
2C4D54 21
2C52AF 2
2C5491 11
2C54CF 7
2C55D3 2
2C56DC 21
2C57CE 0
2C58B9 20
2C58E8 2
2C598A 7
2C59E5 20
2C5A05 38
2C5BB8 14
2C5D34 14
2C61F6 0
2C693E 2
2C6DC1 9
2C6E85 9
2C6FC9 52
2C704F 39
2C71FF 5
2C7600 0
2C768A 20
2C780E 2
2C7BA0 9
2C7CF2 0
2C8158 52
2C81BF 0
2C8217 0
2C8DB1 9
2C9452 2
2C957F 39
2C97B1 2
2C97ED 6
2C9975 1
2C9D1E 2
2C9D65 15
2C9E00 6
2C9EFC 34
2CA042 2
2CA59C 32
2CA79E 2
2CA7EF 13
2CA9F0 14
2CAA8E 61
2CAB00 2
2CAE2B 1
2CB05D 22
2CB301 2
2CB43A 0
2CB68F 2
2CBABA 1
2CBC87 0
2CBE08 0
2CC253 0
2CC546 2
2CC8F5 2
2CCC15 38
2CCC44 6
2CCF58 2
2CCF67 10
2CD05A 47
2CD066 3
2CD1C6 45
2CD2E7 38
2CDB07 9
2CDCD7 46
2CE032 28
2CEA7F 19
2CEDB0 2
2CF0A2 0
2CF0EE 0
2CF1BB 39
2CF295 2
2CF432 24
2CFC8B 14
2CFDA1 21
2CFDAB 17
2CFE4F 3
2CFEE2 27
2CFFEE 15
300505 9
30055C 36
30074D 1
3009C0 17
300C23 39
300D43 11
300EB8 7
300ED5 52
3010B3 47
3010E4 0
30138B 20
3017C8 6
301966 1
301984 2
301ABA 14
301F48 39
302303 42
302364 38
302432 9
3024A9 20
3030F9 24
3035AD 0
3035C5 2
3037B3 2
303855 38
303926 6
303A64 9
303B7C 0
303EA7 9
303FBB 20
304074 39
304240 39
304596 2
30469A 22
30499E 2
304B07 17
304C7E 54
304E1B 2
304F00 14
3050CE 3
3052CB 47
305714 0
3059B7 11
305A3A 21
30636B 0
3066D0 2
306A85 1
307467 1
307496 2
307512 6
30766F 7
307C4A 2
307F10 14
308216 0
308398 24
3083D2 17
308454 14
3085A9 21
308730 2
30894A 9
308AF7 2
308D99 20
308DD4 2
308ECF 2
309048 0
3090AB 0
309435 15
309610 2
30963B 2
3096FB 1
309935 39
30A1FA 2
30A2C2 2
30A30F 2
30A8DB 6
30A998 2
30A9DE 7
30AAE4 2
30AB6A 1
30AEA4 24
30AFCE 15
30B49E 8
30B4B8 7
30B5C2 8
30B930 39
30BB7D 13
30C50F 2
30C6F7 24
30C7AE 1
30C922 24
30CBF8 1
30CC21 39
30CDA7 1
30D042 19
30D16B 47
30D17E 2
30D386 39
30D53E 0
30D587 1
30D6C9 1
30D7A1 0
30D875 0
30D9D9 0
30DCE7 39
30DE4B 8
30E04F 0
30E171 20
30E37A 9
30E396 2
30E7BC 14
30E98E 2
30F31D 39
30F335 2
30F6EF 9
30F772 52
30F7C5 0
30F9ED 6
30FBB8 2
30FC68 8
30FCEB 7
30FD38 4
30FD65 2
30FE31 38
30FFFD 2
3400A3 2
340286 9
340804 23
3408BC 0
340962 32
340A33 23
340A98 2
340AFF 27
341298 0
3412F9 2
3413E8 9
34145F 1
34159E 0
3417EB 19
341CF0 3
341E6B 2
342387 52
3423BA 1
34243E 39
3425BE 5
342840 0
342912 2
342B6E 0
342D0D 1
342EB6 2
342EB7 9
342FBD 12
343111 1
34317F 54
34318F 0
3432E6 54
34363B 0
343654 39
343759 39
343A20 20
343EA4 31
34415D 9
344262 0
3446EC 2
34479A 14
3448ED 19
344B50 39
344DEA 39
344DF7 7
345180 28
345184 2
3451C9 0
345840 2
345A06 55
345E08 26
3460F9 8
3464A9 20
346679 2
346895 52
346987 39
346AC2 2
346BD3 2
346F24 46
347146 2
34735A 19
347839 39
347916 2
347C25 0
347DF6 9
347E00 2
347E39 38
347E5C 30
3480B3 3
3482C5 1
348518 24
34865D 24
348A12 20
348A7B 1
348C5E 0
349454 24
349672 8
349677 39
3497F6 21
34987A 24
3498B5 22
349F7B 34
34A2A2 2
34A395 0
34A8EB 0
34AA8B 1
34AA99 38
34AB37 0
34AB95 24
34AF2C 12
34AFB3 5
34B1EB 0
34B20A 2
34B354 2
34B472 24
34B7DA 24
34B98D 3
34BB26 17
34BE00 1
34C059 0
34C3AC 1
34C515 20
34C7E9 4
34C803 38
34C93D 9
34CDBE 2
34CE00 3
34CE69 38
34CFF6 9
34D270 5
34D693 2
34DAB7 39
34DE1A 9
34DE34 39
34E0CF 39
34E12D 9
34E2FD 0
34E3FB 1
34E6AD 9
34E6D7 19
34E894 8
34E911 15
34EE16 0
34F043 1
34F39A 9
34F62D 55
34F64B 9
34F6D2 54
34F716 8
34FCB9 20
34FCEF 7
34FD6A 0
34FE77 0
380025 9
380195 1
380A94 1
380B40 1
380F4A 0
380FAD 2
3810F0 20
381428 19
3816D1 1
3817C3 20
38184C 6
38192F 38
381A52 35
381F8D 25
382028 2
3821C7 20
3822E2 20
3822F4 2
38256B 11
382656 28
38295A 14
382C4A 21
382DD1 1
382DE8 1
3830F9 7
38378B 2
38384B 15
38396C 2
38420B 30
384554 58
384608 39
3847BC 2
38484C 0
384A80 1
384C4F 2
384FF0 46
38521A 38
385247 2
38539C 0
38549B 39
38563D 11
3859F9 52
3863BB 20
386504 2
3865B2 0
3866F0 0
386893 9
3868A4 1
386A77 1
386E88 39
386EA2 15
386F6B 14
3871DE 0
387862 6
387A0E 9
3880DF 17
388345 8
3886F7 4
3887D5 9
38881E 2
3888A4 0
38892C 0
388A06 1
388ABE 14
388B59 4
388C50 7
388F30 1
389052 2
3890AF 39
389496 1
3894ED 22
3898E9 2
389AF6 1
389CB2 0
389D92 35
389E80 39
38A067 38
38A44B 2
38A4ED 3
38AA3C 1
38AF29 33
38B1DB 52
38B3F7 2
38B54D 0
38BAB0 51
38BAF8 9
38BC01 2
38BD7A 20
38C6BD 3
38C986 0
38CA84 20
38CADA 0
38D40B 1
38D547 21
38D82F 39
38DEAD 9
38E1AA 39
38E2DD 39
38E39F 17
38E60A 3
38EAA7 20
38EB47 2
38EC0D 0
38ECE4 1
38F23E 11
38F554 27
38F6CF 39
38F73D 5
38F7F1 2
38F889 2
38F9D3 0
38F9F5 41
38FB14 2
38FC34 2
38FC98 9
3C01EF 6
3C0518 1
3C058E 2
3C0630 0
3C06A7 8
3C0754 0
3C0771 6
3C0A7A 1
3C135A 3
3C13BB 2
3C15C2 0
3C15FB 2
3C189F 38
3C195E 1
3C1BF8 32
3C1E04 23
3C1EB5 0
3C20F6 1
3C219C 9
3C22FB 0
3C25D7 38
3C25F8 19
3C286D 4
3C2AF4 36
3C2C30 19
3C2CA6 3
3C2EF9 0
3C2EFF 0
3C306F 2
3C3174 4
3C3332 23
3C363D 38
3C366A 2
3C3786 22
3C38F4 6
3C39C8 0
3C46D8 8
3C4711 2
3C4A92 20
3C4DBE 0
3C5282 20
3C52A1 8
3C5447 2
3C576C 1
3C58C2 9
3C591E 28
3C5A37 1
3C5AB4 4
3C5CC4 5
3C6105 24
3C6200 1
3C678C 2
3C6A48 8
3C6AA7 9
3C6D89 0
3C6F9B 39
3C6FEA 54
3C71BF 24
3C77E6 52
3C7843 2
3C7C3F 21
3C7D0A 0
3C8375 11
3C8427 24
3C846A 8
3C869A 2
3C86D1 15
3C8BFE 1
3C8D20 4
3C90E0 2
3C9180 47
3C93F4 2
3C9509 47
3C9BC6 2
3C9C0F 9
3C9D56 2
3CA067 47
3CA10D 1
3CA161 2
3CA2C3 15
3CA348 15
3CA37E 2
3CA581 15
3CA616 15
3CA6F6 0
3CA7AE 39
3CA82A 20
3CA916 2
3CA9F4 9
3CAB8E 0
3CAFB7 3
3CB233 2
3CB6B7 15
3CBBFD 1
3CBCD0 39
3CBD3E 3
3CBDD8 7
3CBF60 0
3CC03E 2
3CC243 38
3CCD36 0
3CCD57 3
3CCD5D 2
3CCD93 7
3CD0F8 0
3CD92B 20
3CDA2A 39
3CDCBC 1
3CDFBD 2
3CE072 0
3CE36B 33
3CE441 5
3CE824 2
3CE90E 24
3CE9F7 9
3CEF8C 33
3CF011 9
3CF591 14
3CF652 39
3CF692 2
3CF72A 38
3CF7A4 1
3CF808 2
3CF862 9
3CF9F0 39
3CFA06 11
3CFA43 2
3CFDFE 9
3CFFD8 2
400634 2
400E85 1
400EF3 39
4011C3 1
4014AD 2
40163B 1
40167E 21
40169F 8
401C83 9
4022D8 24
4025C2 9
402619 0
402BA1 6
402F86 7
403004 0
40313C 3
40331A 0
4035E6 1
403B7B 2
403CFC 0
403F8C 8
4040A7 6
40410D 2
4044FD 16
4045C4 2
40490F 52
404CCA 24
404D7F 0
404D8E 2
404F42 2
405582 38
405CFD 19
405D82 22
405EF6 1
406C8F 0
406F27 2
4070F5 0
4074E0 9
4076A9 2
40786A 17
407A80 38
407C7D 38
407D0F 2
40831D 0
4086CB 23
408805 17
408C1F 14
408E2C 11
408EDF 2
409151 24
40921A 0
4098AD 0
409922 46
409B21 38
409BCD 23
409C28 0
409F38 46
40A108 17
40A2DB 5
40A3CC 9
40A53B 38
40A6B7 9
40A6D9 0
40A8F0 20
40A9CF 5
40ACBF 32
40AE30 8
40B034 20
40B076 21
40B0FA 7
40B15C 2
40B395 0
40B4CD 5
40B607 14
40B6E7 2
40B70E 2
40B837 6
40B89A 52
40B93C 20
40BC60 0
40C3BC 2
40C711 0
40CBA8 2
40CBC0 0
40CD7A 27
40D160 0
40D28A 12
40D32D 0
40D3AE 1
40D4F6 2
40DA5C 0
40DCA5 2
40DE24 1
40E1E4 38
40E230 46
40E3D6 20
40E64B 0
40E99B 1
40EC99 9
40ED00 8
40EDCF 0
40EEDD 2
40F02F 47
40F308 45
40F407 12
40F520 24
40F6BC 5
40F8DF 34
40F946 0
40FAFE 17
440010 0
440049 5
44004D 2
44032C 9
440444 14
44070B 4
441244 20
4413D0 39
441622 11
4416FA 1
441793 24
4418FD 0
4419B6 32
441B88 0
441C7F 17
441CA8 52
441EA1 20
44227C 2
44237C 3
44272E 2
442A60 0
44303F 2
443192 20
443262 39
443583 0
4437E6 52
443D54 5
4441F0 39
444201 5
444687 16
4447CC 32
4448C1 20
444988 9
444ADB 0
444C0C 0
444E1A 1
4455B1 2
4455C4 2
445943 39
4459E3 2
445BED 20
445CE9 1
44650D 5
4466FC 14
446747 2
446A2E 2
446D57 47
446D6C 1
446D7F 5
446EE5 2
447147 3
44746C 6
447654 2
44783E 1
4480EB 17
4482E5 2
448500 9
448C00 16
448F17 1
449046 2
4490BB 0
449160 45
4494FC 22
449BC1 2
449EF9 15
449F46 2
44A038 2
44A191 2
44A3C7 39
44A56E 22
44A642 32
44A7CF 45
44A842 19
44A8FC 0
44AE44 2
44AEAB 14
44AF28 9
44B32D 8
44B4B2 5
44BB3B 4
44C346 2
44C3B6 2
44C65D 0
44C7FC 2
44CB8B 7
44D244 35
44D4E0 6
44D5CC 5
44D791 2
44D832 46
44D884 0
44D9E7 43
44DA30 0
44DF65 3
44E517 9
44E66E 0
44E968 2
44EA30 1
44F09E 0
44F21B 0
44F436 39
44F459 1
44F770 3
44FB42 0
44FB5A 39
44FFBA 39
480020 20
480031 2
4801C5 13
480286 16
4805E2 2
480EEC 8
480FCF 20
481258 2
48128F 2
48137E 1
482254 8
4825F3 2
48262C 0
4827C5 2
4827E2 24
4827EA 1
48282F 39
4829D6 14
482CA0 3
482CD0 2
482CEA 17
482F6B 20
482FD7 2
483177 12
4831B7 24
4831DB 2
48352B 0
483543 14
483871 2
483B38 0
483C0C 2
483FDA 24
483FE9 2
48417B 38
48435A 2
48437C 0
4843DD 5
4844F7 1
484520 9
4846FB 2
48474B 2
4849C7 1
484AE9 20
484BAA 0
484C29 2
484C86 2
484D7E 19
485073 11
485169 1
4851B7 9
4851C5 9
485519 24
485702 2
4857D2 51
485929 7
4859A4 39
485AB6 52
485B39 21
485D60 46
485F08 8
485FDF 39
48605F 7
4860BC 0
4861EE 1
486276 2
486345 2
48684A 9
48706F 2
487412 13
48746E 0
4877BD 14
48785E 5
48794D 1
487B6B 2
487D2E 8
4883B4 14
4886E8 11
488759 3
488764 15
4887B8 28
4888CA 17
4889E7 9
488AE8 15
488C63 2
488EEF 2
48902F 7
489507 14
489BE0 16
489DD1 1
489EBD 20
489ECB 20
48A195 0
48A472 9
48A516 2
48A5E7 12
48A6B8 30
48A74E 39
48A91C 0
48AD08 2
48AD9A 9
48B25D 2
48B423 5
48B4C3 20
48B8A3 0
48BA4E 20
48BCE1 1
48BD4A 2
48BDA7 2
48BF6B 0
48C1EE 2
48C35A 18
48C461 14
48C796 1
48CA43 24
48CDD3 2
48D224 47
48D539 2
48D6D5 4
48D705 0
48DB50 2
48DC2D 2
48DCFB 38
48DF37 20
48E15C 0
48E244 52
48E729 24
48E7DA 46
48E9F1 0
48EB62 45
48EC5B 38
48EE0C 23
48EF61 2
48F17F 9
48F7F1 38
48F8DB 2
48F8E1 38
48FD8E 2
48FDA3 3
4C0220 3
4C034F 9
4C09B4 39
4C0BBE 11
4C0F6E 52
4C10D5 8
4C11AE 24
4C11BF 33
4C14A3 28
4C16F1 39
4C1744 5
4C189A 14
4C1A3D 14
4C1D96 9
4C1FCC 2
4C20B8 0
4C2113 38
4C218C 54
4C21D0 6
4C2578 38
4C2E5E 1
4C2EB4 0
4C2FD7 2
4C3275 0
4C3488 9
4C364E 54
4C3BDF 11
4C3C16 1
4C445B 9
4C494F 39
4C496C 9
4C49E3 3
4C4CD8 39
4C4FEE 13
4C5077 2
4C50F1 14
4C53FD 5
4C5499 2
4C569D 0
4C5739 1
4C57CA 0
4C5F70 9
4C60DE 22
4C617E 2
4C62CD 38
4C62DF 32
4C6371 3
4C63AD 2
4C6641 1
4C66A6 1
4C6BE8 0
4C6F9C 14
4C74BF 0
4C7525 24
4C7625 19
4C77CB 9
4C796E 9
4C7975 0
4C79BA 9
4C7C5F 0
4C7CD9 0
4C7F62 38
4C8093 9
4C875D 57
4C889E 2
4C8BEF 2
4C8D53 2
4C8D79 0
4C97CC 0
4C9992 15
4C9B63 7
4CA56D 1
4CA919 25
4CAA16 46
4CAB4F 0
4CABFC 39
4CAC0A 39
4CAE13 2
4CAEA3 20
4CB04A 9
4CB087 2
4CB16C 2
4CB199 0
4CB910 0
4CBAD7 7
4CBCA5 1
4CBCE9 7
4CBD8F 32
4CC00A 15
4CC64C 3
4CC94F 38
4CC95E 1
4CCBF5 39
4CCC34 17
4CD0CB 2
4CD0DD 2
4CD1A1 2
4CD587 20
4CD629 2
4CD717 19
4CD98F 19
4CDD31 1
4CE0DB 3
4CE6C0 0
4CEAAE 14
4CEB42 9
4CEBD6 24
4CEDFB 21
4CEFC0 5
4CF202 3
4CF55B 2
4CF5DC 32
4CF95D 2
4CFB45 2
50016B 2
5001BB 1
5001D9 2
500238 38
500291 24
5004B8 2
5007C3 5
500B26 2
50131D 17
5014C1 2
5016F4 17
501AC5 11
501D93 2
501FC6 0
5021EC 2
50236D 12
5023A2 0
5026EF 45
50284A 9
502873 2
5029F5 14
502D1D 38
502DA2 9
502F9B 9
503237 0
503275 1
503CC4 18
503CEA 14
503DA1 1
503DC6 3
503EAA 8
503F50 2
504061 38
504172 2
504289 39
50464A 2
50465D 21
504877 2
5049B0 1
504A6E 22
504B9E 2
5050A4 1
50523B 38
505527 7
5056BF 1
50578A 0
50579C 35
50586F 2
505A65 46
505BC2 47
505D7A 39
505DAC 2
505E24 39
506313 52
506391 2
50642B 3
5065F3 20
5066E5 2
50680A 2
5068AC 2
506A03 22
506F77 2
5076AF 9
507705 1
5078B0 2
5078B3 39
507A55 0
507AC5 0
507C6F 9
508140 20
5082D5 0
508492 9
508569 1
50874D 14
508811 3
5089D1 2
508A06 25
508BB9 25
508E49 3
508F4C 3
5091E3 8
5092B9 1
509839 3
509A4C 19
509A88 2
509EA7 1
509F27 2
50A009 3
50A0A4 38
50A1F3 2
50A4C8 1
50A67F 0
50A6D8 0
50A72B 2
50AF4D 39
50B127 0
50B363 5
50B7C3 1
50BC96 0
50BD5F 8
50C7BF 8
50C8E5 1
50CCF8 1
50D2F5 3
50D45C 5
50D4F7 8
50DAD6 3
50DCE7 5
50DE06 0
50E085 9
50E0EF 38
50E24E 39
50E4E0 20
50E538 32
50E7B7 15
50EAD6 0
50EB71 9
50EBF6 21
50EC50 3
50ED3C 0
50F0D3 1
50F4EB 0
50F520 1
50F5DA 5
50F7ED 2
50F958 2
50FA84 8
50FC9F 1
50FE0C 46
540295 2
5404A6 21
540764 2
54077D 22
540910 0
540955 39
540DF9 2
540E2D 15
540E58 14
54102E 2
54104F 1
541149 15
5412CB 2
541310 2
541379 52
5414F3 9
5419C8 15
541F8D 39
54211D 2
54219D 1
542259 2
5422F8 39
5425EA 2
542696 0
54271E 46
542758 17
542A1B 30
542B8D 0
543204 24
5432C7 0
5433CB 0
5434EF 2
543530 52
5439DF 2
543AD6 1
5440AD 1
544249 6
5443B2 24
544408 38
54443B 2
5444A3 1
544617 39
544810 19
5448E6 3
5449DF 65
544C8A 11
544E90 0
54511B 2
545284 2
5453ED 6
5455D5 2
545AA6 24
546009 4
54606D 2
5462E2 0
5464BC 14
546706 14
546990 2
546CEB 9
5471DD 2
54724F 0
547595 8
54778A 20
547975 38
548028 20
5484DC 39
54880E 1
548998 2
548C81 32
548CA0 47
548D5A 9
549209 2
5492BE 1
549963 0
549A8F 16
549B12 1
549F06 38
549F13 0
549F35 19
54A050 21
54A51B 2
54A6DB 2
54A703 8
54AE27 0
54AF97 8
54B121 2
54B802 1
54B80A 23
54BAD6 2
54BD79 1
54BE53 39
54BF64 19
54C415 32
54C480 2
54C80F 8
54CD10 54
54CE82 39
54CF8D 2
54D17D 1
54D60D 32
54D7E3 20
54D9C6 2
54DED3 39
54E019 31
54E15B 2
54E43A 0
54E61B 0
54E6FC 8
54EAA8 0
54EBE9 0
54EF43 2
54F0B1 20
54F201 1
54F294 2
54F607 2
54F6E2 2
54FA3E 1
54FA96 38
54FCF0 1
5800E3 47
5803FB 32
5807F8 38
580AD4 0
581031 52
581122 21
58170C 6
581CF8 9
581F28 2
581FAA 0
582059 3
582071 1
5820B1 20
582429 4
582575 2
582AF7 2
582F40 12
58306E 38
58355D 2
583653 0
583F54 7
58404E 0
584120 8
5843AB 14
584498 3
584822 6
5850ED 32
585595 0
5855CA 0
5856C2 2
585FF6 39
58605F 2
5864C4 0
586B14 0
586C25 9
586D67 9
5873D1 2
5873D8 0
587A6A 14
587E61 27
587F57 0
587F66 2
5882A8 11
5885A2 16
5885E9 16
58874C 47
58879F 2
588A5A 19
588FCF 32
5891CF 9
589351 2
58946B 9
5894AE 2
58957E 2
58961D 9
589A3E 5
58A023 9
58A2B5 7
58A639 1
58A839 9
58A87B 40
58AD12 0
58AE2B 2
58AEA8 2
58B035 0
58B03E 12
58B10F 1
58B623 3
58B965 0
58BAD4 2
58BDA3 12
58BE72 2
58BF25 24
58C38B 1
58C5CB 1
58C6F0 14
58CB52 4
58CE2A 9
58CF79 24
58D061 2
58D312 39
58D349 0
58D50A 45
58D56E 23
58D697 14
58D759 2
58D9C3 17
58E28F 0
58E488 5
58E6BA 0
58EF68 42
58F2FC 2
58F8D7 2
58F987 2
58FB84 9
58FDB1 7
58FFA1 39
5C0214 3
5C0339 2
5C07A6 2
5C0947 0
5C0979 2
5C0A5B 1
5C0CE6 12
5C101E 39
5C10C5 1
5C1648 14
5C167D 2
5C1720 2
5C17CF 13
5C1BF4 0
5C1CB9 15
5C1DD9 0
5C260A 19
5C2E59 1
5C337B 4
5C3400 27
5C345B 32
5C36B8 28
5C3A3D 39
5C3C27 1
5C3E1B 0
5C415A 5
5C475E 31
5C497D 1
5C4CA9 2
5C4DBF 39
5C50D9 0
5C514F 9
5C5181 1
5C5188 17
5C521E 12
5C5230 0
5C5284 0
5C546D 2
5C57C8 38
5C5948 0
5C5F67 9
5C60BA 20
5C625A 34
5C628B 8
5C63BF 8
5C647A 2
5C666C 14
5C6D20 52
5C6F69 51
5C7017 0
5C7075 2
5C70A3 7
5C75AF 40
5C76D5 38
5C78F8 2
5C7D5E 2
5C80B6 9
5C8382 38
5C843C 6
5C865C 1
5C8730 0
5C879C 9
5C899A 8
5C8A38 20
5C8B6B 5
5C8D4E 0
5C9157 2
5C9175 0
5C93A2 47
5C95AE 0
5C9656 46
5C9666 6
5C969D 0
5C97F3 0
5C9960 1
5C9AA1 2
5CA06C 16
5CA39D 1
5CA47D 20
5CA4F4 39
5CA6E6 8
5CA86A 2
5CAAFD 30
5CAC3D 1
5CAC4C 52
5CADCF 0
5CAF06 7
5CB00A 2
5CB26D 9
5CB395 2
5CB43E 2
5CB524 6
5CB901 20
5CBA2C 20
5CBA37 11
5CBBEE 39
5CBD9A 2
5CC0A0 2
5CC1D7 1
5CC307 2
5CC5D4 9
5CC787 2
5CC9D3 5
5CCA1A 11
5CCB99 1
5CCD5B 9
5CCF7F 24
5CD06E 3
5CD2E4 9
5CD89E 2
5CD998 23
5CDAD4 45
5CE0C5 9
5CE42A 9
5CE50C 3
5CE747 2
5CE7A0 38
5CE883 2
5CE8EB 1
5CE91E 0
5CE931 8
5CEA1D 52
5CED8C 20
5CEDF4 1
5CF51A 33
5CF5DA 0
5CF6DC 1
5CF7E6 0
5CF8A1 45
5CF938 0
5CF96A 2
5CF9DD 19
600194 24
6001B1 2
600308 0
6006E3 0
6007C4 14
600810 2
600F6B 0
60109E 2
60123C 2
60128B 34
601466 39
60183A 2
601888 39
601895 19
601AC7 12
601D91 17
602101 14
6021C0 45
602232 43
6026EF 20
60292B 8
602E20 2
6030D4 0
6032B1 8
60334B 0
6036DD 9
6038E0 42
603A7C 8
603AAF 1
603CEE 7
603D29 2
603E5F 0
60452E 9
6045BD 11
6045CB 21
604DE1 2
604F5B 2
605375 2
6055F9 24
605718 9
6057C8 0
605B30 19
605BB4 46
605E4F 2
60634C 23
606525 0
606720 9
60684E 1
606944 0
606BB3 39
606BBD 1
606BFF 12
606C66 9
606DC7 52
606EE8 3
60706C 4
6070C0 0
6073BC 39
6077E2 1
607EC9 0
607ECD 2
607EDD 11
608246 0
608334 2
608373 0
608B0E 0
608C4A 0
608E08 1
608F5C 1
608FA4 38
6091F3 15
609217 0
609316 0
6095BD 0
6096A4 2
6099D1 18
609AC1 0
609BB4 2
60A10A 1
60A2C6 2
60A37D 0
60A44C 21
60A4B7 8
60A4D0 1
60A5E2 9
60A6C5 2
60A751 2
60A8FE 38
60AAEF 2
60AB14 7
60AB67 3
60ABD2 57
60AF6D 1
60B76E 4
60BEB5 17
60BEC4 0
60C547 0
60C5AD 1
60C727 5
60C7BE 16
60C9AA 38
60CE41 2
60D039 0
60D0A9 1
60D4E9 14
60D755 2
60D819 52
60D9A0 18
60D9C7 0
60DD70 0
60DD8E 9
60DE44 2
60DEF3 2
60E327 8
60E32B 9
60E3AC 7
60E5D8 39
60E701 2
60F04D 2
60F189 45
60F18A 2
60F262 9
60F445 0
60F494 52
60F677 9
60F81D 0
60FA9D 2
60FACD 0
60FB42 0
60FDA6 0
60FEC5 0
60FF12 1
64006A 19
64037F 1
6407F6 1
640980 3
640BD7 0
640D22 7
6411A4 17
64136C 39
6413AB 2
641666 60
6416F0 2
6417CD 1
641B2F 1
641CAE 1
641CB0 1
64200C 0
642315 2
642737 52
642753 2
642943 23
642C0F 15
642CAC 2
643150 20
6432A8 9
643E0A 2
643E8C 2
6441E6 0
64497D 9
644C36 9
644ED7 20
645106 20
6451F4 2
6453E0 2
645601 8
645A36 0
645AED 0
645D86 9
645DF4 1
645E10 2
646140 2
64644A 3
6466B3 8
6466D8 1
6467CD 2
646CB2 1
646D2F 0
646D4E 2
646D6C 2
646E60 39
646E69 47
646E97 8
646EE0 9
647002 8
647033 0
6476BA 0
647791 1
647924 2
6479F0 9
647BCE 1
648099 9
648505 39
64899A 7
6489F1 1
6490C1 3
64956C 7
649A63 31
649ABE 0
649C81 50
649E31 3
64A198 2
64A200 3
64A28A 2
64A2F9 13
64A3CB 0
64A5C3 0
64A651 2
64AEF1 27
64B0A6 0
64B0E8 2
64B310 1
64B473 3
64B5C6 12
64B5F2 1
64B708 24
64B853 1
64B9E8 0
64BAA4 39
64BC0C 7
64BC58 9
64BF6B 2
64C2DE 7
64C394 2
64C6D2 35
64C753 0
64CBE9 7
64CC2E 3
64D0D6 1
64D2C4 0
64D4DA 9
64D69A 9
64D7C0 2
64DB38 39
64DB43 17
64DB8B 32
64DBF7 38
64DDE9 3
64E4A5 7
64E682 0
64E7D8 1
64E833 24
64E881 20
64EB8C 35
64EC65 15
64F2FB 32
64F705 2
64F81C 2
64FD29 33
680571 1
6805CA 9
680715 9
680927 0
681324 2
6813F3 5
681401 52
681729 9
681AB2 39
681BEF 2
682737 1
68275F 39
6828CF 20
682F67 0
683421 9
6837E9 5
683E26 9
683EC0 0
684571 2
6845CC 0
6845F1 56
684898 1
684983 2
6849B2 62
684AAE 2
684AE9 1
684DB6 3
684F64 19
68545A 9
6854FD 5
6855D4 35
68572D 25
685ACF 1
685B35 0
685D43 9
686372 2
68644B 0
686725 24
686CE6 11
686DBC 32
687251 43
6872C3 1
68764F 6
687724 8
6877DA 39
6879ED 55
687A64 9
687D6B 1
687FF0 8
6881E0 2
6883CB 0
6885A4 14
68871C 17
6889C1 2
688AF0 39
688F84 2
689423 52
68944A 39
68962E 2
68967B 0
689A87 5
689C70 0
689E29 39
689E6A 2
689FF0 39
68A03E 2
68A0F6 2
68A3C4 47
68A46A 2
68A7B4 2
68A828 2
68A86D 0
68AB09 38
68AB1E 0
68ABBC 3
68AE20 0
68B599 20
68B691 5
68B6B3 24
68B8BB 3
68BFC4 1
68C44C 3
68C44D 17
68C63A 24
68CAC4 0
68CC6E 2
68D79A 43
68D927 2
68D93C 0
68DBCA 0
68DBF5 5
68DDB7 8
68DFDD 3
68E209 2
68E7C2 1
68EBAE 1
68ECC5 9
68EF43 0
68F0B5 2
68F543 2
68F63B 5
68FB7E 0
68FCB6 14
68FCCA 1
68FEF7 0
68FF7B 8
6C006B 1
6C02E0 20
6C047A 2
6C06D6 2
6C0C9A 5
6C0D34 38
6C0DC4 3
6C0E0D 6
6C146E 2
6C1544 11
6C1632 2
6C198F 23
6C19C0 0
6C1A75 2
6C1C71 33
6C1ED7 15
6C23B9 6
6C2483 11
6C24A6 15
6C2636 2
6C2779 11
6C2995 9
6C2B59 19
6C2F2C 1
6C2F80 9
6C2F8A 1
6C3491 2
6C3BE5 20
6C3C7C 34
6C3C8C 19
6C3E6D 0
6C4008 0
6C442A 2
6C483F 3
6C4A85 0
6C4B90 47
6C4CE2 9
6C4D73 0
6C51BF 2
6C51E4 2
6C5563 1
6C558D 2
6C5697 5
6C5AB0 8
6C5AB5 28
6C5C14 14
6C5D3A 11
6C5F1C 18
6C6016 13
6C60D0 2
6C6286 38
6C67EF 2
6C6A77 9
6C6C0F 2
6C709F 0
6C70CB 1
6C71D2 2
6C71D9 46
6C7220 23
6C72E7 0
6C7637 2
6C7E67 0
6C8336 1
6C8814 9
6C8B2F 39
6C8DC1 0
6C8FB5 11
6C92CF 51
6C9466 9
6C94F8 0
6C96CF 0
6C976D 17
6C999D 5
6C9B02 38
6CA100 9
6CA75F 39
6CA780 38
6CAB31 0
6CACC2 1
6CADF8 46
6CAEE3 38
6CB0CE 22
6CB133 0
6CB158 8
6CB227 6
6CB456 24
6CB4FD 2
6CB749 2
6CB7E2 2
6CB7F4 1
6CB881 39
6CC217 20
6CC26B 0
6CC49F 20
6CC7EC 1
6CCDD6 22
6CD032 7
6CD199 15
6CD1E5 2
6CD2BA 39
6CD63F 2
6CD68A 7
6CD704 2
6CD71F 14
6CD94C 15
6CDDBC 1
6CE5C9 0
6CE85C 0
6CE873 8
6CE874 2
6CE907 38
6CEBB6 2
6CEC5A 52
6CF2D8 34
6CF373 1
6CF37F 20
6CF6DA 9
6CF712 38
6CF784 3
6CFE54 9
70039F 24
70041D 24
700514 7
700971 1
70106F 20
70110E 39
701124 0
7014A6 0
70188B 52
70192F 2
701A04 47
701AB8 9
701CE7 9
701F3C 1
702084 52
7022FE 0
702526 38
702605 6
702804 16
70288B 1
702AD5 1
702C09 12
702E22 39
702F35 2
70317F 0
703217 9
703A0E 20
703A51 3
703ACB 4
703C69 0
703EAC 0
7040FF 2
704698 2
7047E9 15
70480F 0
7048F7 12
704D7B 21
704E6B 2
704F57 8
7054F5 2
705681 0
705812 54
705A0F 20
705AAC 1
705E55 16
705FA3 3
7062B8 23
70662A 6
706655 46
7066B9 2
70700D 0
7070AA 5
70720D 18
70723C 2
7072FE 0
707362 2
7073CB 0
707414 45
707781 52
70788B 15
707990 2
707BE8 2
707CE3 2
7081EB 0
7087A7 45
708976 25
708A09 2
708BCD 21
708CB6 2
708D09 38
708F47 15
7090B7 2
709C45 2
709CD1 9
709E29 6
709F2D 39
70A2B3 0
70A6BD 2
70A6CC 9
70A741 43
70A8D3 9
70A8E3 2
70AED5 0
70B13D 1
70B306 0
70B5E8 19
70B7AA 15
70B7E4 51
70B8F6 24
70BB5B 0
70BBE9 3
70BC10 11
70C7F2 2
70C94E 47
70CD0D 9
70CD60 0
70CE8C 1
70CF49 9
70D313 2
70D823 9
70D8C2 9
70D923 15
70DDA8 14
70DDEF 2
70DEE2 0
70E72C 0
70EA5A 0
70ECE4 0
70EF00 0
70F087 0
70F088 12
70F1A1 47
70F8AE 11
70F927 1
70FD45 2
70FD46 1
74042B 18
7404F1 9
7405A5 8
740AE1 2
740CEE 2
740EA4 0
7413EA 9
741575 3
7415F5 0
74190A 1
741BB2 0
7422BB 2
742344 3
7426FF 39
7429AF 52
742F68 46
743174 0
743357 15
7433E9 39
74342B 2
743822 3
7438B7 34
743989 8
743AF4 9
743FC2 32
7440BB 52
7440BE 7
74428B 0
744401 22
74452D 2
74458A 1
7446A0 20
744AA4 39
744CA1 47
744D6D 2
744DBD 24
7451BA 3
7458F3 5
745909 2
745AAA 2
745F00 1
7460FA 2
7463C2 2
74650C 0
746F88 39
747069 2
7470FD 9
74718B 0
7473B4 0
747446 4
747548 5
747827 19
747A90 45
748114 0
7483C2 43
748469 12
748669 14
74867A 19
7486E2 19
74872E 2
74882A 2
748D08 0
748F3C 0
749781 39
749B89 2
749D8F 2
749E75 20
749EAF 0
749EF5 1
74A063 2
74A528 2
74A6CD 0
74A722 7
74A78E 39
74A7EA 5
74AB93 5
74ACB9 43
74B059 17
74B57E 39
74B587 0
74B725 2
74BFC0 34
74C14F 2
74C246 5
74C530 15
74C63B 46
74C929 33
74CA60 30
74D02B 21
74D21D 2
74D423 5
74D558 14
74D637 5
74D6E5 2
74D7CA 54
74D83E 9
74DA88 8
74DADA 23
74DE2B 47
74DFBF 47
74E1B6 0
74E20C 5
74E28C 11
74E2F5 0
74E50B 9
74E543 47
74E5F9 9
74E6B8 7
74E6E2 19
74E9BF 2
74EA3A 8
74EB80 1
74ECB2 5
74EF4B 14
74F06D 46
74F2FA 3
74F9CA 12
74FECE 8
78009E 1
78028B 0
7802F8 3
78034F 38
7804E3 2
7806C9 2
78084D 2
780CB8 9
7811DC 3
781699 2
781735 38
7817BE 2
781881 46
7818A8 2
781C5A 55
781D4A 39
781DBA 2
781FDB 1
7820A5 12
782184 24
782327 1
7824AF 21
7825AD 1
7828CA 30
782B46 9
782B64 57
782BCB 19
782DAD 2
782EEF 38
78305D 39
78312B 39
7831C1 0
78321B 23
783486 38
7834FD 15
7836CC 14
783716 1
783A84 0
783EA1 38
7840E4 1
7844FD 8
784558 43
7845B3 2
7845C4 19
7846D4 1
78471D 1
784859 20
784B87 45
784F43 0
78521A 1
785333 3
78542E 23
785773 2
785860 2
78595E 1
785968 52
785B64 2
785C5E 2
785DC8 7
78605B 8
786256 2
7864C0 0
7867D7 0
786A89 2
786C1C 0
786C84 5
787B8A 0
787E61 0
78843C 6
7885F4 2
78886D 0
788A20 43
788CB5 8
7890A2 39
78923E 38
78929C 9
789682 39
7898E8 23
789ED0 1
789F70 0
789FAA 2
78A03F 5
78A106 8
78A2A0 12
78A3E4 0
78A6A0 32
78A7C7 0
78A873 1
78ABBB 1
78AC44 19
78ACC0 20
78AF08 9
78B46A 2
78B554 2
78BDBC 1
78C1A7 39
78C1AE 32
78C3E9 1
78C5F8 2
78C881 6
78CA04 38
78CA39 0
78CF2F 2
78CFF9 2
78D162 0
78D294 22
78D6B2 56
78D6DC 17
78D6F0 1
78D752 2
78D75F 0
78D840 3
78DD08 52
78DD33 2
78E103 5
78E22C 2
78E36D 24
78E3B5 20
78E3DE 0
78E400 52
78E7D1 20
78E8B6 39
78EB46 2
78EDBC 13
78F09B 2
78F238 1
78F505 45
78F557 2
78F5FD 2
78F7BE 1
78F882 7
78F9B4 38
78FBD8 0
78FD94 0
78FF57 9
7C004D 2
7C0191 0
7C035E 3
7C03AB 3
7C04D0 0
7C0A3F 1
7C0BC6 1
7C10C9 21
7C11BE 0
7C11CB 2
7C1AC0 2
7C1B93 2
7C1C4E 7
7C1C68 1
7C1CF1 2
7C1DD9 3
7C1E52 11
7C214A 9
7C2302 1
7C2499 0
7C296F 0
7C2A31 9
7C2ACA 0
7C2ADB 3
7C2EBD 4
7C2EDD 1
7C33F9 2
7C38AD 1
7C3953 39
7C3985 2
7C3D2B 2
7C3E74 2
7C41A2 38
7C4685 17
7C49EB 3
7C4B26 0
7C4D8F 20
7C5049 0
7C5079 9
7C573C 20
7C5758 20
7C5CF8 9
7C6097 2
7C6130 0
7C6166 5
7C6305 5
7C6456 1
7C646C 7
7C669A 2
7C66EF 52
7C67A2 9
7C67AB 26
7C6B9C 14
7C6D62 0
7C6DF8 0
7C70DB 9
7C7398 24
7C73EB 2
7C752D 1
7C7635 9
7C7668 2
7C787E 1
7C78B2 61
7C7A91 9
7C7B1C 17
7C7D3D 2
7C8530 38
7C87CE 24
7C8931 2
7C8956 1
7C8BB5 1
7C8BCA 8
7C9122 1
7C942A 2
7C94B2 29
7C97E1 2
7C9A1D 0
7C9EBD 24
7CA177 2
7CA1AE 0
7CA23E 2
7CA449 3
7CA62A 20
7CAB60 0
7CB073 16
7CB0C2 9
7CB15D 2
7CB27D 9
7CB30A 39
7CB566 9
7CB59B 8
7CB59F 2
7CBB8A 12
7CC06F 0
7CC0AA 11
7CC180 0
7CC225 1
7CC294 3
7CC2C6 8
7CC385 2
7CC3A1 0
7CC537 0
7CCCB8 9
7CD1C3 0
7CD3E5 2
7CD566 5
7CD661 3
7CD95C 4
7CD9A0 2
7CDFA1 24
7CE9D3 52
7CECB1 0
7CED8D 11
7CEDC6 5
7CF05F 0
7CF0E5 13
7CF31B 7
7CF34D 0
7CF666 25
7CF854 1
7CF90E 1
7CFADF 0
7CFC16 0
7CFD6B 3
80000B 9
80006E 0
80045F 0
800794 1
800C67 0
800CF9 5
801382 2
801844 19
8018A7 1
801934 9
801970 1
8020FD 1
802689 23
802AA8 43
802BF9 52
802D1A 39
802EC3 2
803049 47
8030E0 20
8031F0 1
803253 9
8035C1 3
803773 22
803896 55
8038BC 2
8038FB 9
80398C 1
803C20 2
804126 2
8045DD 9
804786 1
80482C 61
804971 0
804A14 0
804AF2 30
804E70 1
804E81 1
80501B 38
80549C 1
8054D9 2
8054E3 0
8056F2 52
805719 1
8058F8 17
805A04 7
805B65 7
805FC5 0
806036 2
80646F 24
80656D 1
80657C 0
806599 24
80691A 42
806933 2
806C1B 17
806D71 5
806F1C 2
80717A 2
807264 2
807B3E 1
807C0A 39
807C62 32
807D14 2
807D3A 24
808223 0
8086D9 1
8086F2 9
808917 8
808A8B 15
808ABD 1
808DB7 20
808F1D 8
809133 46
80929F 0
80953A 0
809621 18
8096CA 52
8099E7 6
809B20 9
809FF5 1
80A589 46
80A997 0
80AB4D 38
80AD16 3
80AE54 8
80B03D 0
80B07B 39
80B575 2
80B655 9
80B686 2
80B946 38
80B989 0
80BE05 0
80BEAF 32
80C16E 20
80C5E6 11
80C5F2 46
80C755 54
80CC12 2
80CC9C 22
80CE62 20
80CEB9 1
80CF41 18
80CFA2 2
80D09B 2
80D21D 46
80D2E5 12
80D4A5 2
80D605 0
80E1BF 2
80E650 0
80E82C 20
80EA07 8
80EA96 0
80ED2C 0
80F1A4 2
80F3EF 63
80F5AE 32
80FB06 2
8400D2 6
840B2D 1
840D8E 24
84100D 17
84119E 1
84139F 39
84144D 9
8415D3 2
84160C 51
8416F9 8
841B5E 22
841B77 9
841C70 39
8421F1 2
842289 1
842519 1
8425DB 1
84262B 38
842859 5
842999 0
842AFD 20
842B2B 19
842E27 1
842F57 0
843095 52
843497 20
8437D5 1
843835 0
843838 1
843A4B 9
843C99 39
843E92 2
844167 0
844693 3
8446FE 2
844765 2
844BF5 52
845075 2
845181 1
8454DF 2
8455A5 1
845733 11
845B12 2
845CF3 9
845F04 1
8463D6 11
8464DD 2
84683E 9
846878 0
846991 38
846993 20
846FCE 14
84716A 2
84742A 39
847460 39
847637 2
84788B 0
847B57 9
847BEB 19
848506 0
8488E1 0
8489AD 0
848C8D 0
848E0C 0
848EDF 6
848F69 19
8493A0 2
8493B2 39
849437 0
849866 1
849A40 32
849FB5 2
84A134 0
84A466 1
84A6C8 9
84A8E4 2
84A93E 20
84A9C4 2
84AB1A 0
84AC16 0
84AD58 2
84AD8D 0
84B153 0
84B1E2 11
84B1E4 0
84B541 1
84B8B8 17
84BA3B 34
84BE52 2
84C0EF 1
84C5A6 9
84C7EA 6
84C9B2 23
84CC63 2
84CCA8 24
84D328 0
84D3D5 2
84D47E 20
84D6D0 5
84D81B 8
84DBA4 2
84DBAC 2
84DBFC 38
84E342 25
84E657 6
84E986 2
84E9C1 16
84EAED 26
84EEE4 1
84EF18 9
84F3EB 24
84F5EB 39
84F703 24
84FCAC 0
84FCE6 24
84FCFE 0
84FDD1 9
8803E9 14
88074B 7
88108F 2
881196 2
88124E 50
8815C5 2
881908 0
881E5A 0
881FA1 0
88200D 0
882508 63
882510 20
882593 8
8828B3 2
88299C 1
88308A 45
88329B 1
88365F 7
8836CF 2
883A30 20
883D24 4
883F27 2
883FD3 2
884033 2
88403B 2
8841C1 5
884477 2
8844F6 38
884604 3
884D7C 0
8851FB 20
8852EB 3
88532E 9
885395 0
8853D4 2
88541F 4
88548E 15
885A06 14
885DFB 39
8863DF 0
886440 0
886639 2
88665A 0
8866A5 0
8867DC 2
88684B 14
88693D 2
886AB1 15
886B6E 0
886C60 3
886D2D 2
886EEB 2
886FD4 19
88708C 18
8871E5 5
887384 56
887477 2
887598 1
887873 9
88797E 17
887B2C 39
8881B9 2
888322 1
888603 2
888717 34
88892F 2
888E68 2
888FA4 2
889B39 1
889F6F 1
889FFA 52
88A0BE 2
88A2D7 2
88A303 1
88A479 0
88A9B7 0
88ADD2 1
88AE07 0
88AE35 16
88B111 9
88B291 0
88B362 38
88B4A6 17
88B4BE 2
88B7EB 0
88B863 27
88B8D0 14
88B945 0
88BCC1 2
88BD45 1
88BFE4 2
88C08B 0
88C174 39
88C227 2
88C397 3
88C663 0
88C6E8 2
88C9D0 7
88C9E8 6
88CB87 0
88CE3F 2
88CEFA 2
88CF98 2
88D274 39
88D50C 14
88D7F6 21
88D82E 9
88DEA9 26
88E056 2
88E3AB 2
88E87F 0
88E9A4 20
88E9FE 0
88F56E 2
88F7BF 15
88F872 2
8C006D 0
8C04BA 19
8C0C87 38
8C0D76 2
8C0EE3 14
8C0FC9 2
8C14B4 39
8C15C7 2
8C1759 9
8C17B6 2
8C1ABF 1
8C1D96 9
8C210A 8
8C2505 2
8C26AA 0
8C2937 0
8C2DAA 0
8C3401 14
8C3446 2
8C34FD 2
8C3AE3 7
8C3BAD 22
8C426D 2
8C4500 45
8C47BE 19
8C4962 26
8C49B6 15
8C4B14 24
8C5219 55
8C53C3 3
8C554A 9
8C5646 7
8C56C5 12
8C5877 0
8C5AC1 2
8C5AF8 3
8C5EBD 2
8C6422 6
8C64A2 13
8C6794 15
8C683A 2
8C68C8 39
8C6A3B 1
8C6BDB 2
8C6D77 2
8C705A 9
8C71F8 1
8C7712 1
8C7909 20
8C7967 39
8C79F5 1
8C7A00 38
8C7A3D 3
8C7AAA 0
8C7B9D 0
8C7C92 0
8C7CB5 52
8C83DF 38
8C83E1 1
8C83E8 2
8C8474 51
8C8590 0
8C85C1 20
8C861E 0
8C862A 2
8C8D28 9
8C8E0D 39
8C8EF2 0
8C8FE9 0
8C90D3 38
8C986B 0
8C9F3B 27
8CA6DF 8
8CA982 9
8CAAB5 24
8CAACE 3
8CB0E9 1
8CB84A 1
8CB87E 9
8CBEBE 3
8CBFA6 1
8CC121 54
8CC681 9
8CC8CD 1
8CCDE8 12
8CCE4E 24
8CD0B2 3
8CD9D6 3
8CDC02 39
8CDCD4 20
8CDEE6 1
8CDEF9 3
8CDF2C 15
8CE042 15
8CE081 39
8CE117 39
8CE5C0 1
8CE5EF 2
8CE748 32
8CE9B4 33
8CE9EE 9
8CEA48 1
8CEBC6 2
8CEC4B 19
8CEC7B 0
8CEEFD 39
8CF112 17
8CF5A3 1
8CF773 38
8CF8C5 9
8CFABA 0
8CFADD 2
8CFD18 2
8CFDF0 50
8CFE57 0
90004E 52
9000DB 1
900117 2
9002A9 33
900325 2
900628 1
9009D0 44
9009DF 9
900CC8 4
901195 5
9016BA 2
90173F 2
9017AC 2
9017C8 2
90187C 1
901D27 39
9020C2 20
90235B 5
9025F2 2
9027E4 0
902AEE 3
902BD2 2
902C09 0
902E1C 9
90324B 52
9034FC 52
90380C 24
90395F 5
903AA0 38
903C1D 27
903C92 0
903FEA 2
904528 12
90486C 31
90489A 52
9049FA 9
904C81 20
904CE5 52
904E2B 2
905E44 2
9060F1 0
9061AE 9
90623F 0
90633B 1
9064AD 2
906584 9
90671C 2
9068C3 17
906AEB 11
906EBB 52
907240 0
90735A 17
9075BC 38
907841 9
9078B2 3
9079CF 39
907E43 39
90808F 2
90812A 0
908158 0
908175 1
90840D 0
90869B 39
908C43 0
908D6C 0
908D6E 19
908D78 23
909497 2
9094E4 23
9097D5 24
9097F3 1
909838 2
909A4A 8
909B6F 0
909C4A 0
90A25B 0
90A57D 2
90A5AF 2
90A822 5
90ADF7 15
90AE1B 8
90B0ED 0
90B11C 19
90B144 1
90B21F 0
90B622 1
90B686 45
90B931 0
90C115 6
90C119 38
90C1C6 0
90C54A 15
90C710 39
90C7D8 39
90CAFA 4
90CC7A 2
90CCDF 9
90CDB6 52
90CF15 38
90CF7D 27
90D432 39
90D473 15
90D8F3 39
90DD5D 0
90DF7D 16
90E17B 0
90E2BA 9
90E6BA 21
90E868 46
90ECE3 38
90ECEA 0
90EEC7 1
90F157 41
90F1AA 1
90F644 2
90F652 8
90F82E 5
90F970 2
90F9B7 2
90FBA6 52
90FD61 0
90FD73 39
90FFD6 2
940070 38
9400B0 2
9401C2 1
94049C 2
940853 47
9408C7 2
940B19 2
940B83 39
940C6D 8
940C98 0
940E6B 2
940EE7 2
94103E 42
94147A 15
9415B2 2
941625 0
941700 3
941865 22
941882 20
942053 38
942533 2
94261D 2
94286F 39
942A6F 43
942DDC 1
9431CB 15
9432C1 2
94350A 1
943589 2
9437F7 2
9439E5 52
943A91 5
943AF0 38
943CC6 24
943FC2 20
943FD6 0
9440C9 20
9440F3 2
944444 7
944452 42
944560 4
944788 2
945103 1
945244 1
945330 52
9454CE 14
9457A5 20
9458CB 12
945AFC 5
945C9A 0
946010 2
9460D5 20
946372 15
9463D1 1
946424 20
94652D 13
94659C 9
9476B7 1
94772B 2
947BAE 3
947BE7 1
947D77 2
9487E0 3
948AC6 16
948BC1 1
949010 2
949426 0
9495A0 4
9497AE 14
949869 39
949AA9 11
949D57 54
949F3E 30
949F8B 39
94A07D 2
94A4F9 2
94A67E 22
94A7B7 39
94ABFE 38
94AD23 0
94B01F 0
94B10A 1
94B271 2
94B40F 20
94B555 24
94B819 38
94B86D 9
94B97E 24
94BB43 46
94BE46 17
94BF2D 0
94BF80 39
94CBCD 39
94CE0F 2
94CE2C 6
94D00D 2
94D029 14
94D2BC 2
94D331 3
94D54D 2
94D771 1
94D9B3 8
94DB56 6
94DBC9 46
94DBDA 2
94DDF8 36
94DF34 2
94E129 1
94E1AC 32
94E23C 9
94E300 2
94E3EE 39
94E4BA 2
94E686 24
94E6F7 9
94E70B 9
94E7EA 2
94E96A 0
94E979 47
94E98C 38
94E9EE 2
94EA32 0
94EB2C 4
94F128 20
94F6A3 0
94F6D6 0
94F6F2 2
94F929 63
94FE22 2
98006A 39
9800C6 0
9801A7 0
9803D8 0
98063C 1
9809CF 13
980C82 1
980CA5 17
980D51 2
980D6F 1
980DAF 0
9810E8 0
981333 39
9817F1 39
981A35 2
981DFA 1
98226E 5
9822EF 47
98254A 8
982CBC 9
982D68 1
982F86 15
982FF8 2
9835ED 2
98398E 1
983B8F 9
983F60 2
9840BB 19
98415C 12
9843FA 9
9844CE 2
98460A 0
984827 8
984874 2
984B06 2
984BE1 20
984FEE 9
98502E 0
9852B1 1
98541B 9
9857D3 52
98597A 9
985AEB 0
985F41 9
985FD3 11
9860CA 0
986610 39
98698A 0
986CF5 39
986DC8 56
986F60 14
9873C4 31
98751A 2
987A14 11
987EE3 15
9880EE 1
98818A 2
988389 1
98865D 38
98876C 2
988B0A 32
988D46 9
988F00 20
989096 19
9893CC 7
9897CC 8
989AB9 39
989C57 2
989DE5 32
989E63 0
989F1E 2
98A5F9 0
98ACEF 16
98AD1D 2
98AF65 9
98B039 38
98B08B 1
98B379 0
98B3EF 2
98B6E9 12
98B8BA 7
98B8BC 1
98B8E3 0
98BD80 9
98BEDC 2
98C8B8 15
98CA33 0
98CCF3 5
98CDAC 24
98D293 4
98D3D7 2
98D6BB 0
98D6F7 7
98D742 1
98DAC4 8
98DD60 0
98DED0 8
98DF82 32
98E0D9 0
98E743 19
98E7F4 20
98E7F5 2
98E8FA 12
98EE8C 39
98F083 2
98F0AB 0
98F112 32
98F170 45
98F2B3 20
98F428 39
98F4AB 24
98F537 39
98F621 3
98F9CC 33
98FAE3 3
98FB27 1
98FE94 0
98FEE1 0
98FFD0 18
9C0298 1
9C04EB 0
9C0567 2
9C05D6 43
9C0CDF 14
9C1463 33
9C1874 38
9C1A25 0
9C1C12 20
9C1D36 2
9C207B 0
9C216A 8
9C2183 51
9C2595 1
9C28B3 0
9C28EF 2
9C28F7 3
9C293F 0
9C2976 9
9C2A70 52
9C2A83 1
9C2E7A 1
9C2EA1 3
9C2F4E 39
9C2F9D 47
9C305B 52
9C32CE 34
9C35EB 0
9C3708 20
9C37CB 6
9C37F4 2
9C3928 1
9C3AAF 1
9C3DCF 22
9C3E53 0
9C4A7B 38
9C4E36 9
9C4F5F 4
9C4FDA 0
9C50D1 45
9C52F8 2
9C5322 8
9C5467 38
9C5636 2
9C583C 0
9C5884 0
9C5A81 3
9C5C8E 21
9C5CF9 6
9C5F5A 14
9C5FB0 1
9C611D 54
9C635B 39
9C63ED 39
9C645E 58
9C648B 0
9C65B0 1
9C69D1 2
9C6B72 16
9C6C15 11
9C6F52 39
9C713A 2
9C7370 2
9C73B1 1
9C7403 14
9C741A 2
9C746F 2
9C760E 0
9C7613 31
9C7BEF 20
9C7DA3 2
9C823F 2
9C8281 15
9C84BF 0
9C8BA0 0
9C8C6E 1
9C8CD8 20
9C8E99 20
9C8E9C 2
9C924F 0
9C9567 2
9C9613 18
9C99A0 3
9C9C1F 24
9C9D7E 3
9C9E71 2
9C9ED5 3
9CA2F4 8
9CA389 38
9CA513 1
9CA5C0 15
9CA615 8
9CA9E4 39
9CAA1B 11
9CAD97 52
9CAED3 35
9CB2B2 2
9CB2E8 2
9CB400 39
9CB654 20
9CB70D 47
9CBCF0 3
9CBFCD 2
9CC172 2
9CC7D1 55
9CC8E9 5
9CC9EB 22
9CCAD9 38
9CD21E 52
9CD24B 39
9CD35B 1
9CD36D 22
9CD643 23
9CD917 17
9CDA3E 9
9CDBAF 2
9CDC71 20
9CDF03 58
9CE041 38
9CE063 1
9CE33F 0
9CE374 2
9CE635 12
9CE65E 0
9CE6E7 1
9CE82B 15
9CE91C 39
9CEA97 2
9CEC61 2
9CF155 38
9CF1D4 26
9CF387 0
9CF48E 0
9CF531 14
9CF55F 58
9CFA76 0
9CFB77 14
9CFBD5 15
9CFC01 0
9CFC28 0
9CFCE8 9
A0004C 27
A002A5 9
A002DC 5
A00460 22
A00798 1
A0086F 2
A0092E 39
A00BBA 1
A01077 39
A01081 1
A01828 0
A01C8D 2
A01D48 20
A020A6 24
A02195 1
A021B7 22
A022DE 15
A025D7 20
A027B6 1
A02919 19
A02942 9
A02BB8 20
A031DB 2
A03299 18
A03679 2
A0369F 9
A036BC 21
A039F7 7
A03BE3 0
A0406F 2
A040A0 22
A04147 2
A042D1 2
A0445C 2
A0465A 17
A0481C 20
A04A5E 11
A04E04 38
A04EA7 0
A04ECF 0
A04F85 7
A0510B 9
A05272 0
A056B2 58
A056F3 0
A057E3 2
A05950 9
A06090 1
A062FB 27
A06391 22
A06974 2
A06FAA 7
A070B7 2
A071A9 38
A07591 1
A0764E 24
A07817 0
A0782D 0
A07D9C 1
A08069 9
A0821F 1
A085FC 11
A086C6 3
A08869 9
A0889D 2
A088B4 9
A08CF8 2
A08CFD 20
A08D16 2
A09169 7
A091A2 13
A091C8 39
A09208 25
A09347 14
A0941A 14
A0999B 0
A09F7A 23
A0A001 20
A0A0DC 2
A0A309 0
A0A33B 2
A0A3B3 24
A0A3F0 23
A0A4C5 9
A0A8CD 9
A0AB1B 23
A0AC69 1
A0AF12 2
A0AFBD 9
A0B339 9
A0B3CC 20
A0B40F 0
A0B4A5 1
A0B765 24
A0BD1D 33
A0C20D 2
A0C589 9
A0C98B 38
A0C9A0 45
A0CBFD 1
A0CC2B 45
A0CDF3 45
A0CFF5 39
A0D05B 1
A0D0DC 5
A0D1B3 0
A0D2B1 5
A0D365 9
A0D37A 9
A0D3C1 20
A0D722 1
A0D795 0
A0D7A0 2
A0D7F3 1
A0D807 2
A0DD6C 24
A0DDE5 55
A0DE0F 2
A0DF15 2
A0E453 6
A0E70B 9
A0EC80 39
A0EDCD 0
A0F3C1 8
A0F419 38
A0F479 2
A0FB83 2
A0FBC5 0
A0FF0C 32
A400E2 2
A402B9 9
A407B6 1
A40801 5
A408EA 45
A40E75 20
A40F98 14
A41162 62
A41194 18
A41232 14
A41437 32
A416C0 0
A416E7 2
A41731 52
A4178B 2
A41A3A 8
A41F72 19
A42A95 23
A42B8C 22
A42BB0 8
A4307A 1
A43135 0
A434D9 9
A436C7 7
A4373E 2
A438CC 12
A439B3 3
A43B0E 2
A43D78 14
A44027 39
A4423B 9
A44519 3
A446B4 2
A44BD5 3
A44CC8 19
A44E31 9
A45046 3
A4516F 11
A45590 3
A45C27 12
A45D36 20
A45E60 0
A46706 0
A46BB6 9
A46C24 2
A46CF1 1
A46DA4 2
A470D6 17
A47174 2
A475B9 1
A47733 4
A47760 38
A477F3 0
A47952 2
A47B1A 2
A47B2C 38
A47B9D 24
A47CC9 2
A47E39 39
A47EFA 59
A481EE 38
A483E7 0
A48431 1
A48CDB 18
A490CE 15
A492CB 38
A4933F 2
A49947 2
A49A58 1
A49B4F 2
A49DDD 1
A4A46B 2
A4A490 1
A4A930 3
A4AAFE 2
A4AC0F 2
A4AE11 52
A4AE12 52
A4B197 0
A4B1C1 9
A4B61E 2
A4B805 0
A4BA76 2
A4BADB 19
A4BB6D 19
A4BDC4 2
A4BE2B 2
A4BF01 9
A4C0E1 12
A4C337 0
A4C361 0
A4C3F0 9
A4C494 9
A4C54E 2
A4C64F 2
A4C69A 1
A4C6F0 0
A4C74B 2
A4C939 14
A4CAA0 2
A4CCB3 3
A4CCB9 16
A4CF12 24
A4CF99 0
A4D18C 0
A4D1D2 0
A4D23E 0
A4D5C2 32
A4D73C 35
A4D931 0
A4D990 1
A4DB30 47
A4DCBE 2
A4DD58 2
A4E287 3
A4E31B 38
A4E57C 24
A4E731 38
A4E975 0
A4EBD3 1
A4EE57 35
A4F05E 14
A4F1E8 0
A4F33B 39
A4F6E8 0
A4F841 0
A4F933 9
A4FC14 0
A4FF95 38
A802DB 39
A8032A 24
A80556 15
A80600 1
A80C63 2
A81306 15
A81374 54
A8154D 8
A816B2 7
A816D0 1
A81AF1 0
A81B5A 14
A81D16 46
A82066 0
A82316 38
A823FE 7
A824B8 38
A82BB9 1
A82BCD 2
A830BC 1
A8346A 1
A83512 2
A83759 2
A83B5C 2
A83CA5 19
A83ED3 2
A841F4 46
A842A1 8
A842E3 24
A84481 38
A8474A 52
A848FA 24
A8494D 2
A84A28 0
A84B4D 1
A85081 2
A8515B 1
A851AB 0
A852D4 20
A8574E 8
A8595F 9
A85AE0 2
A85B78 0
A85BB7 0
A85BF7 20
A85C2C 0
A85E45 21
A860B6 0
A8637D 23
A864F1 9
A8667F 0
A86A86 3
A86BAD 52
A86DAA 9
A86E4E 2
A86F36 15
A87484 39
A87650 1
A8798D 1
A87B39 38
A87C01 1
A87C45 2
A87CF8 0
A87D12 2
A87E33 38
A87EEA 9
A88055 25
A8817E 0
A88195 1
A88200 27
A886DD 0
A887B3 1
A88808 0
A88940 2
A88C3E 11
A88E24 0
A88FD9 0
A8913D 0
A8922C 7
A89675 17
A8968A 0
A89892 14
A89969 19
A89AD7 38
A89C78 0
A89CED 3
A89FBA 1
A8A648 27
A8A668 39
A8A795 52
A8AA7C 2
A8ABB5 0
A8B13B 20
A8B271 2
A8B57C 26
A8B86E 7
A8BA69 1
A8BB56 0
A8BBCF 0
A8BD27 20
A8BE27 0
A8C092 2
A8C252 2
A8C56F 14
A8C83A 2
A8CA77 5
A8CA7B 2
A8CAB9 1
A8D081 2
A8D4E0 2
A8DB03 1
A8E018 38
A8E3EE 6
A8E544 2
A8E621 5
A8E978 2
A8EF5F 16
A8F266 2
A8F274 1
A8F5AC 2
A8FAD8 0
A8FB40 38
A8FE9D 0
A8FFBA 2
AC007A 0
AC00D0 39
AC040B 65
AC075F 2
AC0775 0
AC0BFB 24
AC0D1B 7
AC1203 9
AC15A2 8
AC15F4 0
AC1615 0
AC162D 20
AC1826 35
AC198E 9
AC1A3D 19
AC1D06 0
AC1E92 1
AC1E9E 3
AC1F74 0
AC220B 21
AC293A 0
AC2B6E 9
AC3184 2
AC3328 2
AC3613 1
AC361B 52
AC3870 18
AC3971 16
AC3A7A 26
AC3C0B 0
AC3EB1 4
AC416A 5
AC4500 0
AC471B 2
AC49DB 0
AC4AFE 27
AC4E91 2
AC51AB 2
AC5A14 1
AC5AF0 7
AC5AFC 9
AC5E14 2
AC5F3E 1
AC5FEA 13
AC606F 38
AC6089 2
AC6175 2
AC61EA 0
AC63BE 5
AC6462 39
AC6490 2
AC675D 9
AC6784 4
AC67B2 24
AC6C90 1
AC7289 9
AC7352 14
AC74B1 9
AC751D 2
AC764C 14
AC7A94 14
AC7BA1 9
AC7E01 2
AC7F3E 0
AC800A 6
AC80FB 1
AC81F3 38
AC8247 9
AC84C6 8
AC853D 2
AC86A3 0
AC87A3 0
AC88FD 0
AC8995 46
AC8BA9 43
AC8C46 3
AC8D34 2
AC8FA9 38
AC8FF8 38
AC9073 2
AC9085 0
AC91A1 19
AC9232 2
AC932F 38
AC936A 2
AC9738 0
AC9929 2
AC9B0A 6
AC9E17 21
ACA31E 20
ACA88E 55
ACAD4B 39
ACAE19 26
ACAFB9 1
ACB3B5 2
ACB57D 47
ACB92F 32
ACBC32 0
ACBCB5 0
ACBD70 2
ACBF71 57
ACC048 13
ACC1EE 3
ACC33A 1
ACC4BD 14
ACC906 0
ACCB51 32
ACCCFC 5
ACCF5C 0
ACCF85 2
ACD074 24
ACD1B8 52
ACD618 13
ACDCCA 2
ACDFA1 0
ACE010 47
ACE215 2
ACE2D3 20
ACE342 2
ACE4B5 0
ACE87B 2
ACED5C 9
ACEE9E 1
ACF108 7
ACF1DF 23
ACF6F7 7
ACF7F3 3
ACF970 2
ACFDCE 9
ACFDEC 0
ACFF6B 2
B00594 47
B00875 2
B00AD5 39
B00CD1 20
B01041 52
B01656 2
B019C6 0
B01F8C 20
B0216F 2
B0227A 20
B02491 2
B02628 51
B02A43 4
B02EE0 2
B03366 15
B03495 0
B0358D 38
B0359F 9
B035B5 0
B03795 7
B03956 22
B03ACE 2
B03CDC 9
B03F64 0
B04502 2
B04692 14
B047BF 1
B047E9 9
B0481A 0
B0487A 8
B04A6A 1
B04AB4 17
B04E26 8
B04F13 19
B05216 52
B05476 1
B05508 2
B05ADA 20
B05B67 2
B05CDA 20
B05CE5 38
B06088 9
B065BD 0
B067B5 0
B06A41 4
B06E72 16
B06EBF 21
B06FE0 1
B0700D 38
B0702D 0
B072BF 45
B0735D 2
B0739C 5
B0754D 38
B075D5 39
B0761B 2
B07994 17
B07B25 19
B07D64 9
B07FB9 22
B08101 2
B083FE 19
B08900 2
B08B92 39
B08C75 0
B09575 8
B0958E 8
B098BC 2
B0995A 2
B099D7 1
B09C63 3
B09FBA 0
B0A460 9
B0A4F0 2
B0A732 24
B0A737 26
B0A7B9 8
B0AA36 14
B0ACD2 39
B0B194 39
B0B21C 24
B0B5C3 14
B0B867 20
B0B98A 22
B0BC7A 58
B0BE76 8
B0BE83 0
B0C19E 39
B0C38E 2
B0C4E7 1
B0C554 23
B0C559 1
B0C787 2
B0C952 14
B0CA68 0
B0CAE7 2
B0CCFE 2
B0CFCB 5
B0D09C 1
B0D576 0
B0D888 54
B0DCEF 9
B0DE28 0
B0DF3A 1
B0E17E 2
B0E235 3
B0E45C 1
B0E4D5 4
B0E5ED 2
B0E5EF 0
B0E5F9 0
B0E892 35
B0EB57 2
B0EC71 1
B0ECDD 2
B0EE45 46
B0EE7B 26
B0F1D8 0
B0F7C4 5
B0FA8B 2
B0FC0D 5
B0FEE5 2
B40421 39
B405A1 3
B407F9 1
B40931 2
B40AD8 6
B40B1D 1
B40EDE 9
B40FB3 15
B414E6 2
B41513 2
B417A8 63
B418D1 0
B41974 0
B41A1D 1
B41BB0 0
B41C30 39
B4205B 14
B42200 36
B42BB9 2
B43052 2
B43161 16
B437D8 23
B43A28 1
B43AE2 2
B440A4 0
B440DC 1
B44326 2
B44506 19
B44BD2 0
B44C3B 33
B4527D 6
B4527E 6
B456E3 0
B457E6 14
B45D50 20
B45F84 39
B460ED 3
B46142 2
B46293 1
B4636F 38
B46921 9
B46BFC 9
B46C47 54
B46D83 9
B46E08 2
B47064 1
B47443 1
B4750E 42
B479A7 1
B47AF1 20
B47C9C 5
B48351 9
B485E1 0
B48655 2
B48901 2
B48A0A 24
B48B19 0
B48C9D 46
B49691 9
B49842 39
B499BA 20
B49CDF 0
B49D02 1
B4A382 32
B4A5AC 14
B4A898 2
B4AE2B 11
B4AEC1 0
B4B024 8
B4B055 2
B4B291 7
B4B362 39
B4B52F 20
B4B676 9
B4B686 20
B4B742 5
B4BFF6 1
B4C26A 41
B4C2F7 2
B4C4FC 3
B4CB57 14
B4CD27 2
B4CE40 1
B4D5BD 9
B4DEDF 39
B4E10F 19
B4E1C4 11
B4E454 5
B4E62A 7
B4E62D 24
B4EF39 1
B4F0AB 0
B4F18C 2
B4F1DA 7
B4F58E 2
B4F61C 0
B4F7A1 7
B4FA48 0
B4FBE4 43
B4FBF9 2
B4FF98 2
B80305 9
B805AB 39
B8060D 25
B80716 15
B808CF 9
B808D7 2
B8098A 0
B8144D 0
B8145C 2
B8165F 7
B817C2 0
B81904 38
B81DAA 7
B81EA4 47
B8208E 54
B8211C 0
B827C5 2
B827EB 10
B82A72 19
B82AA9 0
B82B68 2
B831B5 11
B8374A 0
B83765 14
B837B2 20
B83A5A 20
B83BCC 3
B83C28 0
B83E59 26
B841A4 0
B844D9 0
B8496D 0
B84DEE 27
B84FD5 11
B850D8 3
B851A9 38
B853AC 0
B85600 2
B857D8 1
B85A73 1
B85D0A 0
B85DC3 2
B85E7B 1
B85F98 5
B85FB0 2
B8634D 0
B86B23 56
B86CE0 20
B86CE8 1
B8763F 52
B87826 12
B8782E 0
B87BC5 0
B87BD4 4
B87CD0 2
B87E39 17
B87E40 2
B88198 9
B881FA 0
B88303 20
B8857B 2
B88584 19
B88687 47
B88A60 9
B88AEC 12
B88D12 0
B88E82 2
B88F27 16
B89047 0
B89436 2
B894E7 3
B898AD 17
B89A2A 9
B89FCC 2
B8A175 26
B8A386 23
B8A825 1
B8AC6F 19
B8AE6E 12
B8AF67 20
B8B1EA 2
B8B2F8 0
B8B409 1
B8B81E 9
B8BBAF 1
B8BC1B 2
B8BC5B 1
B8BF83 9
B8C111 0
B8C385 2
B8C68E 1
B8C74A 14
B8C75D 0
B8C9B5 14
B8CA3A 19
B8CB29 19
B8D43E 15
B8D4BC 39
B8D4E7 20
B8D61A 24
B8D6F6 2
B8D7AF 45
B8D9CE 1
B8DAE8 2
B8DB38 4
B8DD71 39
B8E28C 17
B8E3B1 2
B8E60C 0
B8E856 0
B8E937 30
B8EA98 3
B8EE65 47
B8F009 24
B8F0B9 39
B8F12A 0
B8F6B1 0
B8F883 8
B8F934 6
B8FF61 0
BC0358 9
BC091B 9
BC0963 0
BC0EAB 1
BC0F64 9
BC0F9A 23
BC0FF3 20
BC107B 1
BC1485 1
BC1541 38
BC1695 39
BC17B8 9
BC1896 2
BC1AE4 2
BC1D89 17
BC1E85 2
BC20A4 1
BC2228 23
BC25E0 2
BC2DEF 16
BC2EF6 2
BC2F3D 15
BC305B 19
BC325F 33
BC32B2 1
BC3329 6
BC37D3 0
BC3AEA 14
BC3BAF 0
BC3D85 2
BC3ECB 15
BC3F8F 2
BC4486 1
BC455B 1
BC4699 8
BC4760 1
BC4C78 2
BC4CA0 2
BC4CC4 0
BC5274 1
BC52B4 38
BC52B7 0
BC542F 9
BC5436 0
BC5451 1
BC5E33 32
BC6010 27
BC60A7 6
BC6193 3
BC620E 2
BC629C 39
BC64D9 14
BC6778 0
BC69CB 54
BC6AD1 3
BC6B4D 38
BC6C21 0
BC6E64 6
BC6EE2 9
BC72B1 1
BC744B 12
BC7574 2
BC765E 1
BC7670 2
BC76C5 2
BC7737 9
BC79AD 1
BC7ABF 1
BC7B72 2
BC7E8B 1
BC7F7B 2
BC7FA4 3
BC8385 11
BC851F 1
BC8556 52
BC87FA 57
BC89A7 0
BC8CCD 1
BC8D0E 38
BC926B 0
BC9307 1
BC9789 2
BC97E1 51
BC98DF 17
BC9930 2
BC9A53 2
BC9B5E 32
BC9C31 2
BC9EBB 12
BC9FE4 20
BC9FEF 0
BCA080 1
BCA511 22
BCA58B 1
BCA5A9 0
BCA8A6 9
BCA920 0
BCAD28 32
BCAEC5 21
BCB0E7 2
BCB181 55
BCB1F3 1
BCB2CC 1
BCB863 0
BCBAC2 32
BCBB58 0
BCBD84 39
BCC342 54
BCC427 2
BCC6DB 38
BCC746 52
BCCE25 12
BCD074 0
BCD11F 1
BCD177 8
BCD206 2
BCD7A5 20
BCD7D4 26
BCDDC2 24
BCDF58 4
BCE143 0
BCE265 2
BCE63F 1
BCE8FA 14
BCE92F 20
BCEAFA 20
BCEC5D 0
BCEE7B 21
BCF171 9
BCF45F 39
BCF5AC 7
BCF685 23
BCF730 1
BCF88B 39
BCFED9 0
BCFF4D 24
BCFFEB 17
C0060C 2
C006C3 8
C01173 1
C0143D 52
C014B8 38
C01693 3
C0174D 1
C01754 0
C01803 20
C01885 52
C01ADA 0
C0238D 1
C025A5 19
C025E9 8
C0280B 2
C02C5C 0
C02E25 14
C0335E 11
C03379 2
C03532 47
C03896 52
C038F9 38
C0395A 33
C03C59 9
C03D03 1
C03E50 2
C03EBA 19
C03F0E 22
C03FDD 2
C04121 38
C041F6 7
C04442 0
C04754 15
C048E6 1
C04943 39
C049EF 24
C04A00 8
C04E30 24
C04E8A 2
C0515C 39
C0517E 32
C05627 42
C056E3 32
C05B44 3
C06118 8
C06394 0
C064C6 38
C06599 1
C06B55 17
C06DED 32
C07009 2
C07831 2
C07982 28
C083C9 2
C0847A 0
C084E0 2
C087EB 1
C08997 1
C08B05 2
C08C71 17
C08D51 5
C091B9 5
C09296 39
C094AD 39
C0956D 0
C09727 1
C09AD0 0
C09F05 14
C09F42 0
C09FE1 39
C0A0BB 23
C0A53E 0
C0A5E8 9
C0A600 0
C0A938 2
C0B101 39
C0B47D 2
C0B5CD 2
C0B658 0
C0B6F9 9
C0B883 9
C0BC9A 2
C0BDC8 1
C0BDD1 1
C0BFAC 2
C0BFC0 2
C0C9E3 8
C0CB38 52
C0CCF8 0
C0CECD 0
C0D012 0
C0D026 2
C0D193 2
C0D2DD 1
C0D3C0 1
C0D46B 2
C0DCD7 2
C0DCDA 1
C0DD8A 63
C0E018 2
C0E1BE 2
C0E3FB 2
C0E42D 8
C0E434 46
C0E862 0
C0EDE5 14
C0EEFB 13
C0F2FB 0
C0F4E6 2
C0F6C2 2
C0F6EC 2
C0F8DA 52
C0F945 56
C0F9B0 2
C0FD84 39
C0FFA8 2
C0FFD4 22
C403A8 9
C40415 22
C40528 2
C40683 2
C4072F 2
C4084A 38
C40B31 0
C40BCB 3
C40D96 2
C41234 0
C412EC 2
C412F5 23
C41411 0
C41688 2
C416C8 2
C4170E 2
C417FE 52
C418E9 1
C41C07 1
C421B9 39
C42360 9
C42728 39
C4278C 2
C42AD0 0
C42B44 2
C42C03 0
C42C4F 27
C42F90 32
C4345B 2
C4346B 20
C435D9 0
C4366C 7
C43875 30
C43ABE 6
C43D1A 9
C43DC7 22
C43EAB 2
C440F6 14
C4411E 42
C44202 1
C4438F 7
C4447D 2
C44619 52
C4473F 2
C44F33 24
C44F5F 2
C45006 1
C4524F 0
C4576E 1
C457CD 2
C45A86 2
C45AB1 19
C45BBE 24
C45D83 1
C45E5C 2
C4618B 0
C461C7 11
C462EA 1
C46516 20
C46699 15
C467D1 2
C469F0 2
C46AB7 3
C46E1F 8
C47154 8
C4731E 1
C4741E 39
C475AB 9
C475EA 2
C478A2 2
C47D9F 1
C48025 2
C482E1 25
C48466 0
C48508 9
C486E9 2
C488E5 1
C48E8F 52
C4910C 0
C493BB 3
C493D9 1
C49500 5
C49880 0
C49A02 7
C49D08 2
C49DED 11
C49F4C 2
C4A052 17
C4A1AE 2
C4A366 39
C4A402 2
C4A81D 23
C4AA99 2
C4AAC4 33
C4ABB2 15
C4AC59 45
C4ACAA 0
C4AE12 1
C4B301 0
C4B8B4 2
C4BDE5 9
C4C17D 0
C4C36B 0
C4CB76 11
C4CBE1 19
C4D0E3 9
C4D438 2
C4D738 2
C4D8D5 24
C4D987 9
C4DB04 2
C4DD57 24
C4DE7B 2
C4DEE2 24
C4DF39 16
C4E1A1 14
C4E287 2
C4E39F 14
C4E90A 23
C4E984 8
C4EBFF 39
C4F081 2
C4FBAA 2
C4FE5B 14
C4FF1F 2
C4FF22 2
C80210 7
C808E9 7
C809A8 9
C80A35 27
C80CC8 2
C8120B 1
C81451 2
C81479 1
C8154E 9
C816BD 27
C816DA 16
C819F7 1
C81EE7 0
C81F66 19
C81FBE 2
C82158 9
C82832 3
C82A14 0
C82ADD 4
C82B96 24
C82E18 24
C8334B 0
C833E5 2
C8348E 9
C83870 1
C839AC 2
C83A1B 56
C83A6B 26
C83C85 0
C83D97 38
C83DDC 3
C83E9E 2
C83F26 11
C8418A 1
C84AA0 6
C84BD6 19
C84C78 39
C850CE 2
C85142 1
C85195 2
C85895 17
C858C0 9
C85A9F 39
C85ACF 20
C85CCC 3
C85EA9 9
C86000 21
C863F1 6
C864C7 39
C868DE 2
C869CD 0
C86C3D 5
C86F1D 0
C8727E 38
C8787D 23
C87B23 57
C87B5B 39
C87E75 1
C87F54 21
C884CF 2
C88550 0
C889F3 0
C88A9A 9
C88D83 2
C8908A 1
C894BB 2
C89665 11
C8979F 38
C89828 39
C89BAD 2
C89BD7 16
C89D18 2
C89E43 22
C89F0C 17
C89F1A 2
C8A6EF 1
C8A776 2
C8A823 1
C8B1CD 0
C8B29B 9
C8B5AD 20
C8B5B7 0
C8B6D3 2
C8B6FE 40
C8BA94 1
C8BB81 2
C8BC9C 2
C8BCC8 0
C8BD4D 1
C8BD69 1
C8BE19 23
C8BF4C 3
C8BFFE 2
C8C2FA 2
C8C465 2
C8C750 17
C8C9A3 24
C8CA63 2
C8CB9E 9
C8CBB8 20
C8D083 0
C8D10B 38
C8D15E 2
C8D1A9 2
C8D3A3 23
C8D3FF 20
C8D7B0 1
C8D9D2 20
C8DDC9 18
C8DF7C 38
C8E0EB 0
C8E265 9
C8E600 2
C8EAF8 39
C8F09E 24
C8F230 14
C8F319 7
C8F650 0
C8F733 9
C8F750 19
C8FF28 47
CC051B 1
CC0577 2
CC07AB 1
CC07E4 18
CC087B 2
CC088D 0
CC08E0 0
CC08FA 0
CC08FB 8
CC0DF2 17
CC115A 0
CC1531 9
CC1AFA 39
CC1E56 2
CC1E97 2
CC208C 2
CC20E8 0
CC2119 1
CC25EF 0
CC28AA 21
CC29BD 39
CC29F5 0
CC2D83 14
CC2D8C 7
CC2DB7 0
CC2F71 9
CC3296 2
CC32E5 8
CC3429 8
CC3A61 1
CC3D82 9
CC3DD1 2
CC3E5F 20
CC40D0 22
CC4210 3
CC4460 2
CC4463 0
CC464E 1
CC4740 46
CC483A 19
CC4D75 3
CC50E3 24
CC53B5 2
CC5763 54
CC5B31 12
CC5C61 2
CC6023 0
CC60C8 11
CC61E5 17
CC64A6 2
CC660A 0
CC66B2 38
CC68B6 8
CC68E0 0
CC69FA 0
CC6DA0 26
CC6EA4 1
CC785F 0
CC7B35 39
CC7B5C 24
CC7EE7 54
CC812A 15
CC874A 38
CC8826 7
CC88C7 20
CC895E 2
CC89FD 38
CC8CBF 25
CC8DA2 24
CC96A0 2
CC96E5 19
CC988B 6
CC9E00 12
CC9EA2 5
CCA08F 39
CCA12B 28
CCA174 63
CCA223 2
CCA7C1 4
CCAF78 52
CCB0A8 2
CCB0DA 47
CCB11A 1
CCB182 2
CCB255 23
CCB5D1 3
CCB7C4 2
CCBA6F 2
CCBBFE 2
CCBC2B 2
CCBCE3 2
CCC079 45
CCC3EA 17
CCC5E5 19
CCC760 0
CCC95D 0
CCCC81 2
CCD083 20
CCD281 0
CCD73C 2
CCD843 3
CCD9AC 9
CCDBA7 24
CCDEDE 38
CCE686 1
CCE9FA 1
CCEB5E 3
CCED21 38
CCF411 4
CCF735 5
CCF826 1
CCF9E4 9
CCF9E8 1
CCF9F0 1
CCFA00 7
CCFA66 2
CCFB65 12
CCFE3C 1
CCFF90 2
D0034B 0
D003DF 1
D00401 17
D004B0 1
D005E4 2
D00B27 45
D00DF7 2
D011E5 0
D013FD 7
D0154A 39
D015A6 20
D016B4 2
D01769 45
D0176A 1
D017C2 21
D01B49 1
D021F9 43
D022BE 1
D023DB 0
D02544 1
D02598 0
D02788 52
D028BA 16
D02B20 0
D02DB3 2
D03169 1
D03311 0
D03745 8
D03957 47
D039FA 1
D03C1F 9
D03E07 0
D03E5C 2
D03F27 61
D03FAA 0
D040EF 45
D0431E 19
D0460C 19
D0484F 38
D0497C 13
D04D2C 26
D04DC6 20
D04E99 2
D04F7E 0
D05162 6
D05349 47
D05509 12
D0577B 9
D058A5 0
D058A8 39
D05919 39
D059E4 1
D05AFD 16
D05BA8 39
D0608C 39
D06158 2
D06544 0
D06578 9
D065CA 2
D0667B 1
D06726 20
D067E5 19
D06B78 0
D06F82 2
D071C4 39
D07380 2
D076E7 8
D07714 17
D07AB5 2
D07D33 2
D07E01 2
D07E28 20
D07E35 9
D07FA0 1
D0817A 0
D087E2 1
D0880C 0
D08E79 19
D0929E 11
D09466 19
D094CF 2
D097FE 16
D09C7A 3
D09CAE 15
D0A637 0
D0ABD5 9
D0AD08 20
D0B128 1
D0B3C2 63
D0B45D 2
D0BB61 39
D0BF9C 20
D0C050 0
D0C1B1 1
D0C24E 1
D0C5D3 46
D0C5F3 0
D0C637 9
D0C65B 2
D0C730 39
D0C7C0 8
D0D003 1
D0D04B 2
D0D23C 0
D0D2B0 0
D0D3E0 20
D0D783 2
D0D7BE 2
D0DAD7 0
D0DB32 38
D0DD7C 39
D0DF9A 47
D0DFC7 1
D0E140 0
D0E44A 45
D0E782 46
D0EF76 24
D0EFC1 2
D0F3F5 2
D0F405 52
D0F4F7 2
D0F88C 17
D0F928 39
D0F99B 39
D0FCCC 1
D0FF98 2
D40129 51
D4016D 8
D404E6 51
D40F9E 0
D411A3 1
D41761 3
D41A3F 14
D4223F 18
D4258B 9
D42FCA 0
D43538 3
D436DB 14
D437D7 39
D4389C 6
D43A2C 4
D43B04 9
D440F0 2
D4430E 33
D44649 2
D446E1 0
D44D77 38
D44DA4 45
D44F67 2
D4503F 14
D45383 45
D4548B 9
D45763 0
D45D42 38
D45D64 21
D45EEC 3
D45F7A 2
D4612E 2
D4619D 0
D461DA 0
D462EA 2
D463C6 17
D463DE 15
D467D3 14
D468AA 0
D46A6A 52
D46AA8 2
D46BA6 2
D46D6D 9
D46E0E 8
D46E5C 2
D47226 39
D47415 2
D476EA 39
D47954 2
D47AE2 1
D481D7 19
D48564 20
D487D8 1
D48866 2
D48890 1
D48A39 1
D48AFC 24
D48D26 7
D48F33 11
D48FA2 2
D4909C 0
D4910F 5
D49398 38
D49400 2
D494E8 2
D4970B 3
D49A20 0
D49AF6 46
D49DC0 1
D49E05 39
D49FDD 2
D4A148 2
D4A33D 0
D4A651 25
D4A923 2
D4AE05 1
D4AE52 19
D4B110 2
D4B709 39
D4BAFA 14
D4BBC8 15
D4BBE6 2
D4BED9 19
D4C1C8 39
D4C1FC 38
D4C94B 17
D4C9EF 20
D4CBAF 38
D4CBCC 15
D4D252 9
D4D4DA 24
D4D51B 2
D4D659 63
D4D7CF 16
D4D853 9
D4D892 2
D4DA21 3
D4DCCD 0
D4E053 20
D4E22F 26
D4E33F 38
D4E6B7 1
D4E853 32
D4E8B2 1
D4E98A 9
D4ECAB 15
D4F057 12
D4F0EA 3
D4F242 2
D4F32D 9
D4F46F 0
D4F547 4
D4F5EF 20
D4F756 39
D4F7D5 6
D4F98D 24
D4F9A1 2
D4FB8E 0
D8004D 0
D807B6 8
D80831 1
D8097F 39
D80A60 2
D80AE6 39
D80B9A 1
D80D17 8
D80E29 15
D80F99 52
D81068 45
D8109F 2
D8132A 24
D814DF 28
D8150D 8
D81BB5 2
D81C79 0
D81D72 0
D81EDD 14
D81F12 25
D82918 2
D829F8 2
D82A7E 38
D83062 0
D8312C 39
D83134 26
D831CF 1
D832E3 3
D83ADD 10
D83BBF 9
D84008 2
D84489 8
D84732 8
D847BB 2
D8490B 2
D8492F 34
D84A2B 39
D84C90 0
D84FB8 7
D850E6 21
D853BC 18
D85575 1
D855A3 39
D857EF 1
D85982 2
D85B2A 1
D85D4C 8
D85DE2 52
D8630D 17
D86375 3
D867D3 2
D86852 2
D868A0 1
D868C3 1
D86BF7 12
D86BFC 39
D86C63 4
D86D17 2
D87157 18
D87495 39
D87533 38
D876AE 2
D87988 52
D880DC 2
D88863 2
D88ADC 2
D88C73 39
D88C79 4
D88F76 0
D890E8 1
D89403 20
D89695 0
D89AC1 38
D89B3B 2
D89C67 52
D89D67 20
D89E3F 0
D89E61 2
D89EF3 19
D8A01D 24
D8A0E8 39
D8A25E 0
D8A315 15
D8A35C 1
D8A491 2
D8A8C8 39
D8AD49 2
D8AFF1 54
D8B053 3
D8B12A 54
D8B249 2
D8B370 43
D8BB2C 0
D8BC38 24
D8BE1F 0
D8BE65 5
D8BFC0 24
D8C0A6 46
D8C46A 45
D8C4E9 1
D8C771 2
D8C7C8 20
D8CC98 2
D8CE3A 3
D8CF9C 0
D8CFBF 17
D8D090 19
D8D1CB 0
D8D385 20
D8D43C 6
D8D668 25
D8DAF1 2
D8DC40 0
D8DE3A 0
D8E0E1 1
D8E2DF 11
D8E35E 7
D8E593 0
D8E844 39
D8EB46 4
D8EC5E 42
D8EF42 2
D8EFCD 38
D8F15B 24
D8F2CA 9
D8F3BC 47
D8F883 9
D8FBD6 5
D8FC93 9
D8FEE3 23
DC0077 8
DC028E 39
DC0398 7
DC07F8 32
DC080F 0
DC094C 2
DC0B34 7
DC0C5C 0
DC1057 0
DC16B2 2
DC1AC5 15
DC1BA1 9
DC2148 9
DC215C 9
DC21E2 2
DC2727 2
DC2B2A 0
DC2B61 0
DC2D04 15
DC2D3C 2
DC31D1 15
DC333D 2
DC3642 39
DC3714 0
DC3A5E 26
DC3EF8 38
DC415F 0
DC41A9 9
DC44B6 1
DC4546 9
DC45B8 0
DC4628 9
DC4A3E 20
DC4F22 24
DC5193 39
DC5285 0
DC5360 9
DC5392 0
DC5475 24
DC54D7 5
DC5583 14
DC56E7 0
DC6180 2
DC621F 2
DC6672 1
DC680C 20
DC6880 39
DC68EB 12
DC69E2 1
DC6AE7 3
DC6B1B 2
DC6DBC 0
DC6DCD 14
DC7137 39
DC7144 1
DC7196 9
DC71D0 0
DC729B 2
DC7385 2
DC74A8 1
DC7794 2
DC8084 0
DC85DE 46
DC86D8 0
DC8983 1
DC8B28 9
DC8C1B 15
DC8D8A 38
DC9088 2
DC9166 2
DC91BF 5
DC97BA 9
DC9840 11
DC9914 2
DC9A7D 27
DC9B9C 0
DC9FA4 38
DC9FDB 43
DCA0D0 5
DCA120 38
DCA266 52
DCA4CA 0
DCA632 10
DCA782 2
DCA904 0
DCA956 14
DCA971 9
DCB082 38
DCB4C4 11
DCB4CA 14
DCB54F 0
DCB72E 3
DCB7AC 20
DCBFE9 17
DCC2C9 34
DCC49C 1
DCC64B 2
DCC793 38
DCCCE6 1
DCCD18 12
DCCD2F 35
DCCF96 1
DCD26A 32
DCD2FC 2
DCD2FD 2
DCD3A2 0
DCD444 2
DCD7A0 2
DCD916 2
DCD9AE 38
DCDA0C 24
DCDB27 2
DCDCE2 1
DCDFD6 39
DCE55B 4
DCE5D8 39
DCEAE7 23
DCED83 3
DCEE06 2
DCEF09 22
DCEF80 2
DCEFCA 45
DCF110 38
DCF401 19
DCF4CA 0
DCF505 46
DCF756 1
DCF8B9 39
DCFB48 9
DCFE18 8
DCFE23 45
E00084 2
E0036B 1
E005C5 8
E00630 2
E006E6 52
E0071B 20
E00AF6 47
E00C7F 12
E00CE5 2
E013B5 15
E0191D 2
E01954 39
E01CFC 23
E01F2B 38
E01F6A 2
E01F88 3
E01FED 38
E01FFC 17
E0247F 2
E02481 2
E02861 2
E02B96 0
E02BE9 9
E02CB2 18
E02E0B 9
E02E3F 2
E02EFE 33
E0319E 64
E0338E 0
E03676 2
E0383F 39
E03E44 51
E03F49 21
E04007 2
E04102 39
E0469A 22
E046EE 22
E04824 41
E04BA6 2
E04C12 16
E0508B 33
E05A1B 24
E05F45 0
E06267 3
E063DA 43
E063E5 6
E06678 0
E06CC5 2
E06D17 0
E070EA 20
E073E7 20
E0757D 17
E07726 2
E07C13 39
E0806B 3
E0897E 0
E08F4C 9
E091F5 22
E0925C 0
E09467 9
E09796 2
E09806 24
E09861 17
E09971 1
E09D13 1
E09D31 9
E0A1CE 39
E0A3AC 2
E0A670 38
E0AA96 1
E0ACCB 0
E0AEA2 2
E0B52D 0
E0B55F 0
E0B655 3
E0B668 39
E0B9A5 46
E0B9BA 0
E0BAAD 32
E0BB9E 35
E0BDA0 0
E0BE03 47
E0C264 9
E0C377 1
E0C3F3 39
E0C767 0
E0C97A 0
E0CA3C 32
E0CB19 38
E0CB1D 5
E0CB4E 21
E0CBEE 1
E0CC7A 2
E0CCF8 3
E0D045 9
E0D083 1
E0D462 2
E0D464 9
E0D4E8 9
E0D848 19
E0DA90 2
E0DAD7 39
E0DB10 1
E0DB55 19
E0DCFF 3
E0DDC0 15
E0DF13 32
E0E0FC 2
E0E2E6 24
E0E37C 2
E0E751 12
E0EB40 0
E0EE1B 54
E0F442 2
E0F5C6 0
E0F6B5 12
E0F728 5
E0F847 0
E4029B 9
E4072B 2
E40A16 2
E40CFD 14
E40D36 9
E40EEE 2
E41088 1
E4115B 20
E4121D 1
E419C1 2
E4246C 33
E425E7 0
E4268B 2
E426D5 17
E42761 2
E42AAC 11
E42B34 0
E42B79 38
E432CB 1
E433AE 14
E43493 2
E435C8 2
E43883 43
E43BC9 27
E43D1A 51
E43EC6 2
E44097 14
E440E2 1
E44122 13
E44164 38
E442A6 9
E4434B 19
E44519 3
E446DA 3
E44790 14
E447B3 39
E450EB 0
E454E8 19
E458B8 1
E458E7 1
E45AA2 15
E45D75 1
E45E1B 4
E45E37 9
E45F01 10
E46017 9
E4604D 39
E465B8 24
E466AB 39
E468A3 2
E46A35 16
E46F13 23
E470B8 9
E472E2 2
E47684 0
E47723 39
E47727 2
E47CF9 1
E47DBD 1
E47E66 2
E47E9A 39
E48184 38
E48210 2
E48326 2
E484D3 3
E48B7F 0
E48C73 16
E48F1D 2
E4902A 2
E4907E 17
E490FD 0
E492FB 1
E4936A 14
E498D1 11
E498D6 0
E49A79 0
E49ADC 0
E49C67 0
E4A471 9
E4A7A0 9
E4A7C5 2
E4A7D0 2
E4A8B6 2
E4AAE4 3
E4AAEA 47
E4B021 1
E4B224 2
E4B2FB 0
E4B318 9
E4B503 16
E4B555 2
E4B97A 19
E4BCAA 3
E4BD4B 39
E4BEFB 2
E4C2D1 2
E4C32A 8
E4C483 14
E4C63D 0
E4C767 9
E4CA12 39
E4CE8F 0
E4D332 8
E4D373 2
E4D53D 52
E4DB6D 3
E4DC43 2
E4DCCC 2
E4DE40 20
E4E0A6 0
E4E0C5 1
E4E26C 14
E4E4AB 0
E4E749 20
E4EC10 38
E4ECE8 1
E4F004 19
E4F042 4
E4F1D4 15
E4F3C4 1
E4F4C6 22
E4F89C 9
E4F8EF 1
E4FAC4 8
E4FAED 1
E4FAFD 9
E4FB5D 2
E4FD45 9
E4FDA1 2
E8039A 1
E8040B 0
E80688 0
E8088B 2
E81098 20
E81132 1
E8136E 2
E8150E 38
E81CD8 0
E81E92 2
E82689 20
E8288D 2
E82A44 47
E82AEA 9
E82BC5 2
E831CD 24
E83617 0
E83935 20
E83A12 1
E83A97 56
E83F67 2
E84368 39
E8473A 52
E848B8 8
E84A54 3
E84C4A 5
E84D74 2
E84DD0 2
E84E84 1
E84ECE 12
E84F25 45
E84FA7 2
E8508B 1
E85497 1
E85A8B 3
E85B5B 7
E85F02 0
E8617E 47
E8655F 19
E86819 2
E868E7 24
E86BEA 24
E86DCB 1
E86DE9 2
E86E3A 6
E86E44 39
E87865 0
E87F6B 1
E87F95 0
E8802E 0
E88152 0
E88175 39
E884A5 9
E884C6 2
E8854B 0
E886CF 38
E88843 3
E88D28 0
E89120 17
E892A4 7
E89309 1
E89363 38
E894F6 8
E89847 3
E89C25 21
E89D87 56
E89EB4 52
E89F39 38
E89F6D 24
E89F80 42
E8A0CD 12
E8A0ED 32
E8A1F8 39
E8A34E 2
E8A660 2
E8A6CA 2
E8A72F 11
E8A730 0
E8AACB 1
E8ABF3 2
E8AC23 2
E8ACAD 39
E8B0C5 9
E8B1FC 9
E8B265 19
E8B2AC 0
E8B4C8 1
E8B541 39
E8B5D0 19
E8BBA8 14
E8BDD1 2
E8BFB8 9
E8C1D7 29
E8C74F 47
E8C829 9
E8CBA1 38
E8CC18 23
E8CD2D 2
E8D0FC 47
E8D52B 4
E8D765 2
E8D775 2
E8D819 46
E8D87E 5
E8D8D1 20
E8DA20 12
E8DA3E 2
E8DB84 24
E8DE27 8
E8E0B7 56
E8E5D6 1
E8E8B7 45
E8EA4D 2
E8F085 2
E8F2E2 7
E8F375 38
E8F408 9
E8F654 2
E8F724 20
E8F72F 2
E8F791 3
E8F8D0 38
E8F9D4 2
E8FA23 2
E8FB1C 46
E8FBE9 0
E8FCAF 22
E8FD35 2
E8FF98 2
EC01EE 14
EC0273 20
EC086B 8
EC08E5 17
EC0C96 38
EC0D51 0
EC0DE4 5
EC0EC4 52
EC107B 1
EC172F 8
EC1A02 2
EC1A59 42
EC1D7F 39
EC1F72 1
EC2125 56
EC2150 15
EC21E5 56
EC2280 23
EC233D 2
EC237B 39
EC2651 0
EC26CA 8
EC28D3 0
EC2A72 19
EC2BEB 5
EC2C73 0
EC2CE2 0
EC2E98 46
EC30B3 3
EC3586 0
EC388F 2
EC3A52 2
EC3CBB 2
EC4118 3
EC42CC 0
EC4D3E 3
EC4D47 2
EC50AA 20
EC51BC 14
EC5382 2
EC551C 2
EC55F9 52
EC5623 2
EC59E7 11
EC5AA3 2
EC5C84 45
EC6073 8
EC6260 24
EC63D7 9
EC6488 2
EC64C9 24
EC65CC 54
EC6794 20
EC6CB5 39
EC7379 0
EC748C 6
EC753E 2
EC7C2C 2
EC7CB6 1
EC7D11 15
EC8150 0
EC819C 2
EC8263 39
EC8350 11
EC852F 0
EC888F 8
EC8892 17
EC8914 2
EC89F5 18
EC8A4C 39
EC8AC4 5
EC8C9A 2
EC8EB5 20
EC90C1 1
EC94CB 24
EC97E0 32
EC9A74 20
EC9B5B 38
EC9B8B 20
EC9BF3 1
ECA138 5
ECA1D1 2
ECA62F 2
ECA907 0
ECA971 32
ECAA25 1
ECAA8F 2
ECADB8 0
ECADE0 23
ECB1D7 20
ECB5FA 29
ECB878 2
ECC01B 2
ECC342 39
ECC3B0 39
ECC40D 12
ECC5D2 2
ECC89C 32
ECCB30 2
ECCED7 0
ECD09F 3
ECDA3B 24
ECDF3A 15
ECE09B 1
ECE61D 2
ECE660 27
ECE7A7 9
ECEBB8 20
ECED73 17
ECF0FE 39
ECF342 14
ECF35B 38
ECF4BB 19
ECF8D0 2
ECFA5C 3
ECFABC 24
ECFCC6 20
F0038C 46
F0051B 1
F008D1 24
F008F1 1
F00FEC 2
F01898 0
F01AA0 20
F01B24 39
F01B6C 15
F01C13 7
F01DBC 11
F01FAF 19
F01FC7 0
F020FF 9
F02475 0
F0258E 2
F025B7 1
F0272D 5
F02765 45
F02F4B 0
F02F74 21
F02F9E 5
F02FA7 2
F033E5 2
F037CF 2
F03965 1
F03F95 2
F0421C 9
F042F5 2
F04347 2
F04DA2 19
F04F7C 5
F051EA 40
F05501 2
F057A6 9
F05A09 1
F05B7B 1
F05C19 20
F05C77 4
F05CD5 0
F061C0 20
F0625A 16
F063F9 2
F065AE 1
F06728 14
F06BCA 1
F06C5D 3
F06C73 38
F06D78 14
F06E0B 11
F0704F 1
F0728C 1
F072EA 4
F0766F 0
F077C3 9
F07807 0
F07959 21
F07960 0
F079E8 14
F07BCB 52
F07D68 23
F08173 5
F084C9 39
F08A76 1
F0921C 20
F09838 2
F0989D 0
F09919 41
F099B6 0
F099BF 0
F09BB8 2
F09E4A 9
F09FC2 43
F09FFC 55
F0A0B1 2
F0A225 5
F0A35A 0
F0A731 8
F0A951 2
F0AB1F 39
F0B0E7 0
F0B11D 38
F0B13F 2
F0B2B9 9
F0B3EC 0
F0B429 3
F0B479 0
F0B4D2 23
F0B61E 9
F0BF97 6
F0C1F1 0
F0C371 0
F0C42F 2
F0C478 2
F0C725 0
F0C850 2
F0C8B5 2
F0CBA1 0
F0CD31 1
F0D1A9 0
F0D2F1 5
F0D31F 0
F0D415 9
F0D4E2 19
F0D5BF 9
F0D793 0
F0D7AA 17
F0DBE2 0
F0DBF8 0
F0DCE2 0
F0E4A2 2
F0E77E 1
F0ED19 39
F0EE10 1
F0EE7A 0
F0EF86 4
F0F002 52
F0F0A4 5
F0F336 8
F0F564 1
F0F5BD 24
F0F61C 0
F0F6C1 30
F0F7E7 2
F0F7FC 2
F0FAC7 2
F0FEE7 2
F40228 1
F40270 19
F40304 4
F4032A 5
F40343 20
F40616 0
F40669 9
F409D8 1
F40E01 0
F40E22 1
F40F24 0
F412DA 39
F412FA 24
F41A9C 3
F41BA1 0
F41D6B 2
F41F88 39
F421CA 0
F42679 9
F42981 15
F42A7D 8
F42B8C 1
F42D06 39
F42E48 39
F42E7F 20
F4308B 3
F430B9 20
F431C3 0
F434F0 0
F437B7 0
F438C1 2
F43909 20
F439A6 0
F43A7B 39
F43BD8 9
F4419E 2
F4428F 1
F44588 2
F44637 9
F44C7F 2
F44EE3 9
F4559C 2
F45C89 0
F460E2 3
F462DC 2
F4631F 2
F463FC 15
F46412 6
F4645D 56
F465A6 0
F46AD7 11
F46ADD 47
F46B8C 52
F46D04 21
F46D2F 8
F46D3F 9
F46DE2 39
F470AB 15
F47190 1
F47946 2
F47960 2
F47B09 9
F47B5E 1
F47DEF 1
F48139 34
F483CD 8
F4848D 8
F487C5 2
F48B32 3
F48C50 9
F48CEB 23
F48E09 38
F48E38 19
F48E92 2
F492BF 43
F4939F 52
F49634 9
F49F54 1
F49FF3 2
F4A475 9
F4A4D6 2
F4A59D 2
F4A997 34
F4AFE7 0
F4B1C2 33
F4B301 9
F4B5AA 39
F4B78D 2
F4B7B3 15
F4B7E2 52
F4B8A7 39
F4BBC7 15
F4BEEC 0
F4BF80 2
F4C248 1
F4C714 2
F4C88A 9
F4CB52 2
F4CE23 9
F4CE46 20
F4CFA2 24
F4D108 9
F4D488 0
F4D620 14
F4D9FB 1
F4DBE3 0
F4DCF9 2
F4DD06 1
F4DEAF 2
F4E2C6 43
F4E3FB 2
F4E451 2
F4E4AD 39
F4E5F2 2
F4E84F 39
F4E8C7 0
F4EC38 8
F4EE08 19
F4F15A 0
F4F1E1 17
F4F26D 8
F4F28A 2
F4F309 1
F4F524 17
F4F5A5 38
F4F5D8 4
F4F5DB 3
F4F5E8 4
F4F647 39
F4F951 0
F4FBB8 2
F4FE3E 0
F4FEFB 1
F800A1 2
F80113 2
F801B4 7
F80377 0
F8042E 1
F8075D 2
F80CF3 7
F80D43 52
F80D60 34
F80DAC 20
F80DF0 39
F80FF9 4
F81093 0
F81308 38
F81654 9
F81A2B 4
F81A67 8
F81EDF 0
F81F32 17
F820A9 2
F82229 38
F823B2 2
F82551 35
F82793 0
F82819 47
F828C9 2
F82B7F 2
F82D7C 0
F82E3F 2
F82F65 2
F82FA8 52
F832E4 21
F83441 9
F83869 7
F83880 0
F83B7E 2
F83DFF 2
F83E95 2
F83F51 1
F84288 0
F8461C 6
F84ABF 2
F84CDA 2
F84D89 0
F84DFC 32
F84E17 6
F84E58 1
F84E73 0
F85329 2
F854B8 5
F854F6 46
F856C3 39
F85971 9
F85B6E 1
F85C4D 38
F85E0B 16
F85EA0 9
F85F2A 38
F860F0 20
F86214 0
F8633F 9
F864B8 39
F8665A 0
F866D1 52
F86EEE 2
F86FB0 8
F86FC1 0
F8710C 3
F871A6 0
F87394 22
F87588 2
F877B8 1
F87907 2
F87928 39
F87D3F 2
F87D76 0
F884F2 1
F887F1 0
F88C21 8
F88F07 1
F88FCA 4
F894C2 9
F89522 2
F895C7 7
F895EA 0
F896FE 7
F89753 2
F898B9 2
F898EF 2
F89A25 2
F89A78 2
F89B6E 38
F89E94 9
F8A26D 34
F8A2D6 47
F8A34F 39
F8A45F 3
F8A9D0 7
F8AB82 3
F8AC65 9
F8AD24 16
F8AF05 2
F8B132 2
F8B156 19
F8B1DD 0
F8B46A 20
F8B54D 9
F8B95A 7
F8BAE6 38
F8BC12 19
F8BF09 2
F8C39E 2
F8C3CC 0
F8C4AE 14
F8C4FA 14
F8CAB8 19
F8CE07 33
F8CFC5 17
F8D027 35
F8D0AC 6
F8D0BD 1
F8D111 8
F8DA0C 52
F8DB88 19
F8DE73 2
F8DFA8 39
F8E079 17
F8E4E3 9
F8E5CE 0
F8E61A 1
F8E7A0 15
F8E811 2
F8E877 58
F8E903 23
F8E94E 0
F8F1B6 17
F8F1E6 1
F8F21E 9
F8F7B9 2
F8FCE1 5
F8FE5E 9
F8FFC2 0
FC0012 1
FC017C 52
FC0296 3
FC039F 1
FC041C 14
FC0736 2
FC0FE6 6
FC1193 2
FC122C 2
FC15B4 20
FC1803 2
FC183C 0
FC1910 1
FC1999 3
FC1A11 15
FC1BD1 2
FC1CA1 38
FC1D2A 15
FC1D3A 2
FC1D43 0
FC1F19 1
FC253F 0
FC2A46 16
FC2A9C 0
FC2D5E 39
FC2FAA 38
FC315D 0
FC3497 21
FC3CD7 25
FC3F7C 2
FC3FDB 20
FC4009 39
FC4203 1
FC4482 9
FC449F 39
FC47D8 0
FC48EF 2
FC492D 5
FC4DA6 2
FC4EA4 0
FC51B5 2
FC5557 0
FC5703 27
FC5B8C 3
FC5F49 33
FC643A 1
FC64BA 3
FC65B3 2
FC65DE 5
FC66CF 0
FC671F 25
FC73FB 2
FC7516 23
FC7774 9
FC7FF1 20
FC8417 2
FC84A7 45
FC862A 2
FC8743 2
FC8A3D 39
FC8AF7 39
FC8C11 11
FC8F90 1
FC923B 38
FC936B 1
FC9435 2
FC94CE 39
FC9C98 62
FC9CA7 0
FC9FFD 32
FCA0F3 2
FCA13E 1
FCA183 5
FCA5D0 14
FCA621 1
FCA667 5
FCA9F5 3
FCAA81 0
FCAAB6 1
FCAB90 2
FCB3BC 9
FCB467 24
FCB69D 33
FCB6D8 0
FCB9DF 17
FCBCD1 2
FCBE7B 15
FCC233 21
FCC2DE 45
FCC734 1
FCC897 39
FCD436 17
FCD733 8
FCD749 5
FCD848 0
FCD908 3
FCDBB3 45
FCDE90 1
FCE26C 0
FCE33C 2
FCE557 38
FCE8C0 24
FCE998 0
FCE9D8 5
FCECDA 43
FCF136 1
FCF152 6
FCF5C4 24
FCF738 2
FCF77B 2
FCF8AE 9
FCFA21 39
FCFC48 0
DIVUI_OUI_EOF
cat > "$DIR/divui.asp" <<'DIVUI_ASP_EOF'
<!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.0 Transitional//EN" "http://www.w3.org/TR/xhtml1/DTD/xhtml1-transitional.dtd">
<html xmlns="http://www.w3.org/1999/xhtml">
<!-- DIVUI-PAGE-MARKER -->
<head>
<meta http-equiv="X-UA-Compatible" content="IE=Edge"/>
<meta http-equiv="Content-Type" content="text/html; charset=utf-8"/>
<meta http-equiv="Pragma" content="no-cache"/>
<meta http-equiv="Expires" content="-1"/>
<link rel="shortcut icon" href="images/favicon.png"/>
<link rel="icon" href="images/favicon.png"/>
<title>DivUI</title>
<link rel="stylesheet" type="text/css" href="index_style.css"/>
<link rel="stylesheet" type="text/css" href="form_style.css"/>
<script type="text/javascript" src="/state.js"></script>
<script type="text/javascript" src="/general.js"></script>
<script type="text/javascript" src="/popup.js"></script>
<script type="text/javascript" src="/help.js"></script>
<script type="text/javascript" src="/validator.js"></script>
<link rel="stylesheet" type="text/css" href="/ext/divui/divui.css?v=4.3.3" onerror="this.onerror=null;this.href='/user/divui/divui.css?v=4.3.3'"/>
<script>
var custom_settings = <% get_custom_settings(); %>;
function initial() { show_menu(); var b = document.getElementById('dv-body'); if (b) b.innerHTML = '<div class="box">DivUI\'s page files are missing. In SSH run: <b>/jffs/addons/divui/divui.sh mount</b></div>'; }
</script>
<script src="/ext/divui/divui.js?v=4.3.3"></script>
<script>if (!window.DV_LOADED) document.write('<script src="/user/divui/divui.js?v=4.3.3"><\/script>');</script>
</head>
<body onload="initial();" class="bg">
<div id="TopBanner"></div>
<div id="Loading" class="popup_bg"></div>
<iframe name="hidden_frame" id="hidden_frame" src="" width="0" height="0" frameborder="0"></iframe>
<form method="post" name="form" action="start_apply.htm" target="hidden_frame">
<input type="hidden" name="current_page" value=""/>
<input type="hidden" name="next_page" value=""/>
<input type="hidden" name="modified" value="0"/>
<input type="hidden" name="action_mode" value="apply"/>
<input type="hidden" name="action_wait" value="1"/>
<input type="hidden" name="action_script" value=""/>
<input type="hidden" name="preferred_lang" id="preferred_lang" value="<% nvram_get("preferred_lang"); %>"/>
<input type="hidden" name="firmver" value="<% nvram_get("firmver"); %>"/>
<input type="hidden" name="amng_custom" id="amng_custom" value=""/>
</form>
<table class="content" align="center" cellpadding="0" cellspacing="0">
<tr>
<td width="17">&nbsp;</td>
<td valign="top" width="202"><div id="mainMenu"></div><div id="subMenu"></div></td>
<td valign="top">
<div id="tabMenu" class="submenuBlock"></div>
<table width="98%" border="0" align="left" cellpadding="0" cellspacing="0"><tr><td align="left" valign="top">
<table width="760px" border="0" cellpadding="5" cellspacing="0" class="FormTitle" id="FormTitle">
<tr><td bgcolor="#4D595D" valign="top">
<div id="dv">
<a class="skip" href="#dv-body">Skip to DivUI content</a>
<div class="hd"><div><h1 class="formfonttitle m0">DivUI</h1><div class="sub" id="dv-sub">Ad blocking control panel</div></div></div>
<dialog id="dv-dlg" aria-labelledby="dv-dlg-t"><form method="dialog"><h3 id="dv-dlg-t">Please confirm</h3><p id="dv-dlg-m"></p><input id="dv-dlg-in" class="in" type="text" name="dv-name" autocomplete="off" spellcheck="false" maxlength="24" hidden aria-labelledby="dv-dlg-m"/><div class="row dlg-b"><button type="submit" value="no" class="btn" id="dv-dlg-no">Cancel</button><button type="submit" value="ok" class="btn g" id="dv-dlg-ok">Continue</button></div></form></dialog>
<div style="margin:4px 0 8px" class="splitLine"></div>
<div id="dv-msg" class="msg" role="status" aria-live="polite"></div>
<div id="dv-body" tabindex="-1"></div>
</div>
</td></tr></table>
</td></tr></table>
</td>
<td width="10" align="center" valign="top">&nbsp;</td>
</tr>
</table>
<div id="footer"></div>
</body>
</html>
DIVUI_ASP_EOF
cat > "$DIR/divui.js" <<'DIVUI_JS_EOF'
window.DV_CSS = `/* DivUI 4.1 design tokens: Merlin teal-grey base, one type scale (12/13/14/16/20/24), 4/8px corners, 8px spacing */
#dv{--page:#121A1F;--surface:#1C272E;--surface-2:#24323A;--line:#344751;--ctl:#24323A;--ctl-hi:#2F414B;--ctl-line:#4E6672;
	--text:#F1F5F7;--muted:#A9BBC3;--accent:#2DD4BF;--amber:#FBBF24;--blue:#60A5FA;--rose:#FB7185;--green:#34D399;
	--ok:#34D399;--warn:#FBBF24;--bad:#F87171;--title:#F1F5F7;--focus:#FDE68A;--primary:#0F766E;--primary-hi:#0D8577;
	--r-sm:4px;--r-md:8px;--r-pill:999px;--s1:4px;--s2:8px;--s3:12px;--s4:16px;
	--fs-xs:12px;--fs-sm:13px;--fs-md:14px;--fs-lg:16px;--fs-xl:20px;--fs-2xl:24px;
	background:var(--page);border-radius:12px;padding:14px;
	color:var(--text);font-family:system-ui,-apple-system,"Segoe UI",Roboto,Arial,sans-serif;font-size:var(--fs-md);line-height:1.45;color-scheme:dark;
	-webkit-tap-highlight-color:rgba(255,210,122,.25)}
#dv .box,#dv .card,#dv .pcard,#dv .pausebar,#dv .hero,#dv dialog{--muted:#A9BBC3}
#dv *{box-sizing:border-box}
#dv :focus-visible{outline:2px solid var(--focus);outline-offset:2px}
#dv :focus:not(:focus-visible){outline:none}
#dv .skip{position:absolute;left:-9999px;top:0;background:var(--focus);color:#000;padding:var(--s2) var(--s3);border-radius:var(--r-sm);z-index:50}
#dv .skip:focus{left:var(--s2)}
#dv h1.formfonttitle{font-size:var(--fs-xl)}
#dv .hd{display:flex;align-items:center;justify-content:space-between;gap:var(--s2);margin:2px 0 var(--s2)}
#dv .sub{color:var(--muted);font-size:var(--fs-xs)}
#dv .sm{font-size:var(--fs-xs)}
/* tabs: section row + sub row */
#dv .tabs{display:flex;gap:var(--s1);background:var(--surface);padding:var(--s1);border-radius:10px;margin:var(--s2) 0 0;flex-wrap:wrap;border:1px solid var(--line)}
#dv .tab{font:inherit;font-weight:600;padding:var(--s2) var(--s4);cursor:pointer;background:transparent;border:0;border-radius:var(--r-md);color:var(--muted);min-height:38px;flex:1 1 auto}
#dv .tab:hover{background:var(--surface-2);color:#fff}
#dv .tab.on{background:var(--primary);color:#fff;box-shadow:0 2px 8px rgba(15,118,110,.45)}
#dv .subtabs{display:flex;gap:var(--s4);flex-wrap:wrap;border-bottom:1px solid var(--line);padding:0 var(--s2);margin:var(--s2) 0 var(--s3)}
#dv .stab{font:inherit;font-size:var(--fs-sm);font-weight:600;padding:var(--s2) 2px;border:0;border-bottom:3px solid transparent;background:transparent;color:var(--muted);cursor:pointer;min-height:36px;margin-bottom:-1px}
#dv .stab:hover{color:#fff;border-bottom-color:var(--line)}
#dv .stab.on{color:var(--accent);border-bottom-color:var(--accent)}
#dv .tabs+#dv .box,#dv .tabs~.hero{margin-top:var(--s3)}
/* status line */
#dv .hero{display:flex;align-items:center;gap:var(--s3);background:linear-gradient(135deg,#0E3B34,#13302E);border:1px solid #1F6B5E;border-radius:12px;padding:var(--s4);margin:var(--s3) 0}
#dv .hero.warn{background:linear-gradient(135deg,#3D3112,#2B2412);border-color:#7A5E1A}
#dv .hero.bad{background:linear-gradient(135deg,#43191C,#2E1517);border-color:#7F2A30}
#dv .hero .dot{width:14px;height:14px;border-radius:50%;flex:none;background:var(--ok);box-shadow:0 0 0 4px rgba(124,219,138,.18)}
#dv .hero.warn .dot{background:var(--warn);box-shadow:0 0 0 4px rgba(255,213,79,.18)}
#dv .hero.bad .dot{background:var(--bad);box-shadow:0 0 0 4px rgba(255,138,128,.18)}
#dv .hero-w{font-size:var(--fs-2xl);font-weight:800;letter-spacing:-.2px}
#dv .hero.ok .hero-w{color:var(--green)}#dv .hero.warn .hero-w{color:var(--amber)}#dv .hero.bad .hero-w{color:var(--bad)}
#dv .hero-f{color:var(--muted);font-size:var(--fs-sm);font-variant-numeric:tabular-nums}
/* cards and boxes */
#dv .cards{display:grid;grid-template-columns:repeat(auto-fit,minmax(160px,1fr));gap:var(--s2);margin-bottom:var(--s3)}
#dv .card{background:var(--surface);border:1px solid var(--line);border-top:3px solid var(--line);border-radius:10px;padding:var(--s3) var(--s4);min-width:0}
#dv .card.t-teal{border-top-color:var(--accent)}#dv .card.t-amber{border-top-color:var(--amber)}#dv .card.t-blue{border-top-color:var(--blue)}#dv .card.t-rose{border-top-color:var(--rose)}#dv .card.t-green{border-top-color:var(--green)}
#dv .kpi .v{font-size:28px;font-weight:800;line-height:1.15}
#dv .k{color:var(--muted);font-size:var(--fs-xs);text-transform:uppercase;letter-spacing:.4px}
#dv .v{font-size:var(--fs-xl);font-weight:700;margin-top:3px;overflow-wrap:anywhere;font-variant-numeric:tabular-nums}
#dv .ok{color:var(--ok)}#dv .bad{color:var(--bad)}#dv .warn{color:var(--warn)}#dv .v.acc{color:var(--accent)}#dv .v.amb{color:var(--amber)}#dv .v.blu{color:var(--blue)}
#dv .box{background:var(--surface);border:1px solid var(--line);border-radius:12px;padding:var(--s4);margin-bottom:var(--s4)}
#dv .box h3{margin:calc(-1 * var(--s1)) 0 var(--s3);padding-bottom:var(--s2);border-bottom:1px solid var(--line);font-size:var(--fs-lg);font-weight:700;color:var(--title);text-wrap:balance;display:flex;align-items:center;gap:var(--s2)}
#dv .box h3:before{content:"";width:4px;height:18px;border-radius:2px;background:var(--accent);flex:none}
#dv .box.alertbox{border-left:4px solid var(--amber)}
#dv details summary{cursor:pointer;color:var(--muted);font-size:var(--fs-sm)}
#dv .row{display:flex;gap:var(--s2);align-items:center;flex-wrap:wrap}
#dv .row>*{min-width:0}
/* controls */
#dv input.in,#dv select,#dv input[type=time]{font:inherit;font-size:var(--fs-sm);background:#0E151A;color:#fff;border:1px solid var(--ctl-line);min-height:34px;padding:0 var(--s2);border-radius:var(--r-md)}
#dv input.in:focus,#dv select:focus,#dv textarea:focus{border-color:var(--accent)}
#dv select option{background:var(--surface);color:#fff}
#dv textarea{font-family:ui-monospace,Menlo,Consolas,monospace;font-size:var(--fs-sm);width:100%;height:72px;background:#0E151A;color:#fff;border:1px solid var(--ctl-line);border-radius:var(--r-sm);padding:var(--s2)}
#dv .btn{font:inherit;font-size:var(--fs-sm);font-weight:600;background:transparent;color:#E2ECEF;border:1px solid var(--ctl-line);border-radius:var(--r-md);padding:7px var(--s4);cursor:pointer;min-height:34px;touch-action:manipulation;transition:background-color .15s,border-color .15s,color .15s}
#dv .btn:hover{background:var(--surface-2);border-color:#7B98A5;color:#fff}
#dv .btn:active{transform:translateY(1px)}
#dv .btn.g{background:var(--primary);border-color:var(--primary);color:#fff}#dv .btn.g:hover{background:var(--primary-hi);border-color:var(--primary-hi)}
#dv .btn.r{background:transparent;border-color:#B4474F;color:#FCA5A5}#dv .btn.r:hover{background:#7F1D24;color:#fff}
#dv .btn.s{padding:3px var(--s2);font-size:var(--fs-xs);min-height:28px}
#dv .btn[disabled]{opacity:.45;cursor:default;transform:none}
#dv .list{max-height:360px;overflow:auto;border:1px solid var(--surface-2);border-radius:var(--r-sm);margin-top:var(--s2);overscroll-behavior:contain}
#dv .it{display:flex;align-items:center;gap:var(--s2);padding:var(--s1) var(--s2);border-bottom:1px solid var(--surface-2);font-family:ui-monospace,Menlo,Consolas,monospace;font-size:var(--fs-xs)}
#dv .it:hover{background:var(--surface-2)}#dv .it .d{flex:1;overflow-wrap:anywhere}
#dv .msg{padding:var(--s2) var(--s3);border-radius:var(--r-sm);margin:6px 0 10px;display:none}
#dv .msg.ok{display:block;background:#0E3B2C;color:#BBF7D0;border-left:4px solid var(--green)}
#dv .msg.bad{display:block;background:#43191C;color:#FECACA;border-left:4px solid var(--bad)}
#dv .msg.info{display:block;background:#132F45;color:#DBEAFE;border-left:4px solid var(--blue)}
#dv .verdict{font-size:var(--fs-xl);font-weight:700;margin:6px 0}
#dv table.t{width:100%;border-collapse:collapse;font-size:var(--fs-sm);font-variant-numeric:tabular-nums}
#dv table.t td{padding:5px 6px;border-bottom:1px solid var(--surface-2)}
#dv table.t td.n{text-align:right;color:var(--muted);width:60px}
#dv .tw{overflow-x:auto}
#dv .pcard{border:1px solid var(--line);border-radius:var(--r-md);padding:var(--s3);margin:var(--s2) 0;background:#2B3A3F}
#dv .pcard.strict{border-left:4px solid #E0A33A}#dv .pcard.open{border-left:4px solid #6FA8DC}#dv .pcard.normal{border-left:4px solid #6C7A7E}
#dv .pill{display:inline-block;padding:2px var(--s2);border-radius:var(--r-pill);font-size:var(--fs-xs);font-weight:700}
#dv .pill.strict{background:#5A4520;color:#F5C76B}#dv .pill.open{background:#20405A;color:#9CC7EE}#dv .pill.normal{background:var(--surface-2);color:#C8D3D6}
#dv .dirty{color:#F5C76B;font-size:var(--fs-sm)}
#dv .dev-sel{min-width:140px}
#dv .muted{color:var(--muted)}
#dv .mono{font-family:ui-monospace,Menlo,Consolas,monospace;font-size:var(--fs-xs);overflow-wrap:anywhere}
#dv .two{display:grid;grid-template-columns:1fr 1fr;gap:var(--s3)}
#dv .src{display:flex;gap:10px;align-items:flex-start;padding:9px 4px;border-bottom:1px solid var(--surface-2)}
#dv .src:last-child{border-bottom:0}#dv .src .bd{flex:1;min-width:0}#dv .src .nm{font-weight:700}
#dv .badge{display:inline-block;font-size:var(--fs-xs);padding:1px 6px;border-radius:var(--r-pill);margin-left:6px;vertical-align:middle;background:var(--ctl);color:#E0E8EA;font-weight:400}
#dv .badge.rec{background:#2E7D4F}#dv .badge.al{background:#2F5E8A}#dv .badge.w{background:#5E5A2A}
#dv .sw{position:relative;width:40px;height:22px;flex:none;margin-top:2px}
#dv .sw input{position:absolute;opacity:0;inset:0;margin:0;cursor:pointer}
#dv .sw span{position:absolute;inset:0;background:var(--ctl);border-radius:var(--r-pill);pointer-events:none;transition:background-color .2s}
#dv .sw span:before{content:"";position:absolute;width:18px;height:18px;left:2px;top:2px;background:#fff;border-radius:50%;transition:transform .2s}
#dv .sw input:checked+span{background:#2E9E5B}#dv .sw input:checked+span:before{transform:translateX(18px)}
#dv .sw input:focus-visible+span{outline:2px solid var(--focus);outline-offset:2px}
#dv .sw input:disabled+span{opacity:.5}
#dv .gauge{height:10px;background:var(--surface-2);border-radius:var(--r-pill);overflow:hidden;margin:6px 0}
#dv .gauge div{height:100%;border-radius:var(--r-pill)}
#dv .svbar{position:sticky;top:0;z-index:5;background:var(--page);padding:var(--s2) 0;border-bottom:1px solid var(--surface);margin-bottom:10px}
#dv .svgrid{display:grid;grid-template-columns:repeat(auto-fill,minmax(168px,1fr));gap:var(--s1) var(--s2)}
#dv .svit{display:flex;align-items:center;gap:6px;padding:7px 8px;border-radius:var(--r-md);cursor:pointer;user-select:none;font-size:var(--fs-sm);border:1px solid var(--line);background:#17222A}
#dv .svit:hover{background:var(--surface-2);border-color:#4E6672}
#dv .svit.on{background:#3B1519;border-color:#B4474F;color:#FFE4E6}
#dv .svit input{accent-color:#F43F5E}
#dv .svit.chg{border-color:var(--title)}
#dv .svit input{margin:0}
#dv .svit .nm2{flex:1;line-height:1.25;min-width:0}
#dv .svit .p,#dv .svit .l{font:inherit;font-size:var(--fs-xs);padding:0 6px;border-radius:var(--r-pill);border:0;cursor:pointer;line-height:18px}
#dv .svit .p{background:#6B5A2A;color:#FFE9A8}#dv .svit .l{background:#2F5E8A;color:#D5EBF7}
#dv .svhd{display:flex;align-items:center;justify-content:space-between;gap:var(--s2);flex-wrap:wrap;margin-bottom:var(--s3);padding-bottom:var(--s2);border-bottom:1px solid var(--line)}
#dv .svhd h3{border:0;padding:0;margin:0}
#dv .svhd a{color:var(--title);font-size:var(--fs-xs);margin-left:var(--s2);cursor:pointer;text-decoration:underline}
#dv .pausebar{display:flex;align-items:center;gap:var(--s2);flex-wrap:wrap;background:var(--surface);border:1px solid var(--line);border-left:4px solid var(--amber);border-radius:12px;padding:var(--s3) var(--s4);margin-bottom:var(--s3)}
#dv .pausebar.on{background:#3D3112;border-color:#7A5E1A}
#dv .pausegrid{display:grid;grid-template-columns:repeat(auto-fill,minmax(88px,1fr));gap:var(--s2);margin-top:var(--s2)}
#dv .day{display:inline-block;padding:3px var(--s2);border-radius:var(--r-pill);background:var(--surface-2);color:#C8D3D6;cursor:pointer;font-size:var(--fs-xs);margin:2px;user-select:none}
#dv .day.on{background:#2E9E5B;color:#fff}
#dv .lg td{font-size:var(--fs-sm);padding:3px 6px;border-bottom:1px solid var(--surface-2);vertical-align:middle}
#dv .lg .st{font-size:var(--fs-xs);padding:1px 6px;border-radius:var(--r-pill)}
#dv .lg .st.blocked{background:#9A3B36}#dv .lg .st.ok{background:#2E7D4F}#dv .lg .st.cached{background:#2F5E8A}
#dv .hc{display:flex;gap:10px;padding:7px 4px;border-bottom:1px solid var(--surface-2)}
#dv .hc .ic{width:18px;text-align:center;font-weight:700}
#dv .hc .tt{font-weight:700;min-width:140px}
#dv .mt0{margin-top:4px}#dv .mt1{margin-top:6px}#dv .mt2{margin-top:8px}#dv .mt3{margin-top:10px}#dv .mb1{margin-bottom:6px}#dv .mb2{margin-bottom:8px}#dv .mb3{margin-bottom:10px}#dv .my1{margin:6px 0}#dv .m0{margin:0}#dv .jb{justify-content:space-between}#dv .g6{gap:6px}#dv .g8{gap:8px}#dv .fw{flex-wrap:wrap}#dv .db{display:block}#dv .f1{flex:1}#dv .fwn{font-weight:400}#dv .pt2{padding-top:8px}#dv .py2{padding:8px 0}#dv .bt{border-top:1px solid var(--surface-2)}
/* dialog */
#dv dialog{background:var(--surface);color:#fff;border:1px solid var(--line);border-radius:var(--r-md);padding:var(--s4);max-width:min(440px,92vw);overscroll-behavior:contain}
#dv dialog::backdrop{background:rgba(0,0,0,.55)}
#dv dialog h3{margin:0 0 var(--s2);font-size:var(--fs-lg);color:var(--title)}
#dv dialog p{margin:0 0 var(--s3);white-space:pre-line;color:#E6EEF0}
#dv dialog input.in{width:100%;margin-bottom:var(--s3)}
#dv .dlg-b{justify-content:flex-end}
/* touch screens: 44px targets */
@media (pointer:coarse){
	#dv .btn,#dv .tab,#dv .stab,#dv input.in,#dv select,#dv input[type=time]{min-height:44px}
	#dv .btn.s{min-height:40px;padding:6px var(--s3)}
	#dv .svit{padding:10px 8px}
}
@media (max-width:640px){
	#dv .two{grid-template-columns:1fr}
	#dv .cards{grid-template-columns:repeat(2,minmax(0,1fr))}
	#dv .tabs{display:grid;grid-template-columns:repeat(5,minmax(0,1fr));gap:3px}
	#dv .tab{padding:var(--s2) 2px;font-size:var(--fs-sm);text-align:center}
	#dv .subtabs{overflow-x:auto;flex-wrap:nowrap;overscroll-behavior-x:contain}
	#dv .stab{white-space:nowrap}
	#dv .hero-w{font-size:var(--fs-lg)}
	#dv .hc{flex-wrap:wrap}#dv .hc .tt{min-width:0}
}
@media (prefers-reduced-motion:reduce){#dv *,#dv *:before{transition:none!important;animation:none!important}#dv .btn:active{transform:none}}
#dv .row>h3{flex:1;margin:0}
/* 4.2: family cards on the Dashboard */
#dv .kids{display:grid;grid-template-columns:repeat(auto-fit,minmax(230px,1fr));gap:var(--s2)}
#dv .kid{background:var(--surface-2);border:1px solid var(--line);border-left:4px solid var(--green);border-radius:10px;padding:var(--s3)}
#dv .kid.warn{border-left-color:var(--amber)}#dv .kid.bad{border-left-color:var(--rose)}
#dv .kid-n{font-size:var(--fs-lg)}
#dv .kid-s{font-size:var(--fs-md);font-weight:700;margin:6px 0 2px}
#dv .kid.ok .kid-s{color:var(--green)}#dv .kid.warn .kid-s{color:var(--amber)}#dv .kid.bad .kid-s{color:var(--rose)}
#dv .kid select{flex:1;min-width:110px}
#dv .btn.lnk{border:0;background:none;color:var(--accent);padding:0 4px;min-height:0;font-size:var(--fs-xs);text-decoration:underline}
#dv details>summary{cursor:pointer;font-weight:700;padding:6px 0}
#dv .box a.sm{color:var(--accent);font-weight:600}
`;
/* DivUI page script (served from the router next to the status files) */
/* The router's web server sends .css files with a type browsers refuse as a stylesheet,
   so the stylesheet is fetched and applied here (fetch does not care about the type). */
(function () {
	if (window.DV_CSS) { var s0 = document.createElement('style'); s0.id = 'dv-css'; s0.textContent = window.DV_CSS; document.head.appendChild(s0); return; }
	var me = document.currentScript, src = me && me.src ? me.src : '';
	if (!src) return;
	var url = src.replace(/divui\.js(\?.*)?$/, 'divui.css$1');
	fetch(url, { credentials: 'same-origin' }).then(function (r) { return r.ok ? r.text() : ''; }).then(function (t) {
		if (!t || document.getElementById('dv-css')) return;
		var st = document.createElement('style'); st.id = 'dv-css'; st.textContent = t;
		document.head.appendChild(st);
	}).catch(function () {});
})();
var DV = { base: null, st: null, lists: { allow: [], deny: [], wc: [] }, busy: false, tab: 'dash', sel: {}, lastTest: null };
var LISTS = {
	allow: { name: 'Allowlist', help: 'Domains here are never blocked (with Diversion 6, their subdomains too). Changes apply right away.' },
	deny: { name: 'Denylist', help: 'Extra domains you want blocked. With Diversion 6 this also blocks their subdomains.' },
	wc: { name: 'Wildcard denylist', help: 'Blocks a domain and every subdomain (e.g. example.com also blocks ads.example.com). Applies at the next Diversion list update.' }
};
function el(id) { return document.getElementById(id); }
// text placed inside a quoted string in an onclick: escape for JavaScript, then for the HTML attribute
function jq(s) { return esc(String(s == null ? '' : s).replace(/\\/g, '\\\\').replace(/'/g, "\\'").replace(/[\r\n\u2028\u2029]/g, ' ')); }
function esc(s) { return String(s == null ? '' : s).replace(/[&<>"']/g, function (c) { return { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]; }); }
var NF = (window.Intl && Intl.NumberFormat) ? new Intl.NumberFormat('en-US') : null;
function fmt(n) { n = +n || 0; return NF ? NF.format(n) : n.toString().replace(/\B(?=(\d{3})+(?!\d))/g, ','); }
/* ----- dialogs (replace confirm / prompt / alert) ----- */
function dvDialog(o) {
	return new Promise(function (resolve) {
		var d = el('dv-dlg');
		if (!d || !d.showModal) {
			if (o.input) { resolve(window.prompt(o.msg, o.value || '')); return; }
			if (o.info) { window.alert(o.msg); resolve(true); return; }
			resolve(window.confirm(o.msg)); return;
		}
		el('dv-dlg-t').textContent = o.title || (o.info ? 'Note' : (o.input ? 'Enter a name' : 'Please confirm'));
		el('dv-dlg-m').textContent = o.msg;
		var inp = el('dv-dlg-in');
		inp.hidden = !o.input; inp.value = o.value || '';
		el('dv-dlg-ok').textContent = o.ok || (o.info ? 'OK' : (o.input ? 'Save' : 'Continue'));
		el('dv-dlg-ok').className = 'btn ' + (o.danger ? 'r' : 'g');
		el('dv-dlg-no').hidden = !!o.info;
		var back = document.activeElement;
		d.onclose = function () {
			var ok = d.returnValue === 'ok';
			if (back && back.focus) try { back.focus({ preventScroll: true }); } catch (e) {}
			resolve(o.input ? (ok ? inp.value : null) : ok);
		};
		d.returnValue = '';
		d.showModal();
		(o.input ? inp : el('dv-dlg-ok')).focus();
	});
}
function ask(msg, opts) { opts = opts || {}; opts.msg = msg; return dvDialog(opts); }
function askName(msg, value) { return dvDialog({ msg: msg, input: true, value: value }); }
function note(btn) { dvDialog({ msg: btn.getAttribute('data-note') || '', info: true }); }
/* ----- one click handler for data-act buttons (no quoting inside onclick strings) ----- */
var ACTS = {};
document.addEventListener('click', function (e) {
	var t = e.target.closest ? e.target.closest('[data-act]') : null;
	if (!t || !document.getElementById('dv').contains(t)) return;
	var f = ACTS[t.getAttribute('data-act')];
	if (f) { e.preventDefault(); f(t, e); }
});
ACTS.tab = function (b) { go(b.getAttribute('data-tab')); };
ACTS.group = function (b) { goGroup(b.getAttribute('data-group')); };
ACTS.note = function (b) { note(b); };
function sleep(ms) { return new Promise(function (r) { setTimeout(r, ms); }); }

function getFile(name) {
	return fetch(DV.base + name + '?t=' + Date.now(), { cache: 'no-store', credentials: 'same-origin' })
		.then(function (r) { if (!r.ok) throw new Error('HTTP ' + r.status); return r.text(); });
}
function findBase() {
	var c = ['/ext/divui/', '/user/divui/'], i = 0;
	return new Promise(function (res) {
		(function next() {
			if (i >= c.length) { DV.base = c[0]; return res(false); }
			var b = c[i++];
			fetch(b + 'status.htm?t=' + Date.now(), { cache: 'no-store', credentials: 'same-origin' })
				.then(function (r) { if (!r.ok) throw 0; return r.text(); })
				.then(function (t) { DV.st0 = JSON.parse(t); DV.base = b; res(true); })
				.catch(next);
		})();
	});
}

/* Send one command to the router through the Merlin Addons API */
function send(op, list, items, ackLimit, onPosted, extra) {
	var id = String(Date.now()).slice(-9);
	custom_settings.divui_cmd = id + ';' + op + ';' + (list || '-') + ';' + (items || '-');
	if (extra) custom_settings.divui_d1 = id + ':' + extra; else delete custom_settings.divui_d1;
	var page = location.pathname.replace(/^\//, '');
	var p = new URLSearchParams();
	p.append('current_page', page); p.append('next_page', page);
	p.append('action_mode', 'apply'); p.append('action_wait', '1');
	p.append('action_script', 'start_divuirun');
	p.append('amng_custom', JSON.stringify(custom_settings));
	return fetch('/start_apply.htm', { method: 'POST', body: p, credentials: 'same-origin' })
		.then(function () { if (onPosted) onPosted(); return op === 'up_chunk' ? pollAck(id, 0, ackLimit || 150) : poll(id, 0); });
}
function pollAck(id, n, lim) {
	return sleep(n ? 200 : 150).then(function () {
		return getFile('ack.htm').then(function (t) { return JSON.parse(t); }).catch(function () { return null; });
	}).then(function (a) {
		if (a && String(a.id) === id) return { req: { ok: a.ok !== false, id: id }, n: a.n };
		if (n > lim) { var e = new Error('The router did not answer in time. Reload the page and try again.'); e.noAck = true; throw e; }
		return pollAck(id, n + 1, lim);
	});
}
function poll(id, n) {
	return sleep(n ? 700 : 500).then(function () {
		return getFile('status.htm').then(function (t) { return JSON.parse(t); }).catch(function () { return null; });
	}).then(function (st) {
		if (st && st.req && String(st.req.id) === id) { DV.st = st; return st; }
		if (n > 85) throw new Error('The router did not answer in time. Make sure DivUI is installed, then reload this page.');
		return poll(id, n + 1);
	});
}
function loadLists() {
	return Promise.all(['allow', 'deny', 'wc'].map(function (k) {
		return getFile(k + '.htm').then(function (t) { DV.lists[k] = t.split('\n').filter(Boolean); }).catch(function () { DV.lists[k] = []; });
	}));
}
function setBusy(b, text) {
	DV.busy = b; DV.busyQuiet = b && text === '';
	lockBtns();
	if (b && text !== '') showMsg('info', text || 'Working…');
}
// buttons are locked while a command the person started is running (not during a quiet refresh)
function lockBtns() {
	var lock = DV.busy && !DV.busyQuiet, bs = document.querySelectorAll('#dv-body .btn');
	for (var i = 0; i < bs.length; i++) if (!bs[i].hasAttribute('data-keep')) bs[i].disabled = lock;
}
function showMsg(kind, text) { var m = el('dv-msg'); m.className = 'msg ' + kind; m.textContent = text; }

function waitIdle(n) { return DV.busy && n < 300 ? sleep(300).then(function () { return waitIdle(n + 1); }) : Promise.resolve(); }
function run(op, list, items, busyText) {
	if (!DV.busy) return runNow(op, list, items, busyText);
	if (busyText === null) return Promise.resolve(null);   // a quiet refresh is not needed while something else runs
	if (busyText) showMsg('info', 'Waiting for the router… then: ' + busyText);
	return waitIdle(0).then(function () { return DV.busy ? null : runNow(op, list, items, busyText); });
}
function runNow(op, list, items, busyText) {
	var quiet = busyText === null;
	setBusy(true, quiet ? '' : busyText);
	return send(op, list, items).then(function (st) {
		return Promise.all([loadLists(), fetchSources(), fetchServices(), loadDevices(), loadAlerts()]).then(function () {
			setBusy(false);
			if (!quiet || !st.req.ok) showMsg(st.req.ok ? 'ok' : 'bad', st.req.msg || 'Done');
			render();
			return st;
		});
	}).catch(function (e) { setBusy(false); showMsg('bad', e.message); return null; });
}

/* Split long lists into small batches (custom settings are size-limited) */
function batches(arr) {
	var out = [], cur = [], len = 0;
	arr.forEach(function (d) {
		if (len + d.length + 1 > 1400 && cur.length) { out.push(cur); cur = []; len = 0; }
		cur.push(d); len += d.length + 1;
	});
	if (cur.length) out.push(cur);
	return out;
}
function editList(op, list, domains) {
	if (!domains.length) return Promise.resolve();
	if (DV.busy) return waitIdle(0).then(function () { return DV.busy ? null : editList(op, list, domains); });
	var bs = batches(domains), tot = { n: 0, skip: 0, bad: 0 }, i = 0, okAll = true, lastMsg = '';
	setBusy(true, (op === 'add' ? 'Adding ' : 'Removing ') + domains.length + ' domain(s)…');
	function step() {
		if (i >= bs.length) return Promise.resolve();
		var b = bs[i++];
		if (bs.length > 1) showMsg('info', 'Batch ' + i + ' of ' + bs.length + '…');
		return send(op, list, b.join(',')).then(function (st) {
			tot.n += st.req.n; tot.skip += st.req.skip; tot.bad += st.req.bad;
			if (!st.req.ok) okAll = false; lastMsg = st.req.msg;
			return step();
		});
	}
	return step().then(loadLists).then(function () {
		setBusy(false);
		var word = op === 'add' ? 'Added ' : 'Removed ';
		var m = bs.length > 1 ? word + tot.n + (tot.skip ? ', ' + tot.skip + ' already handled' : '') + (tot.bad ? ', ' + tot.bad + ' invalid' : '') : lastMsg;
		showMsg(okAll ? 'ok' : 'bad', m + (okAll ? '' : ''));
		DV.sel = {};
		render();
	}).catch(function (e) { setBusy(false); showMsg('bad', e.message); });
}

function parseDomains(text) {
	var seen = {}, good = [], bad = [];
	text.replace(/#.*$/gm, '').split(/[\s,;]+/).forEach(function (t) {
		if (!t || /^(0\.0\.0\.0|127\.0\.0\.1|::1?|::)$/.test(t)) return;
		var d = t.toLowerCase().replace(/^\|\|/, '').replace(/\^.*$/, '').replace(/^[a-z]+:\/\//, '')
			.replace(/[\/?#:].*$/, '').replace(/^\*\./, '').replace(/^\.+|\.+$/g, '');
		if (d.length <= 253 && /^[a-z0-9_]([a-z0-9_-]*[a-z0-9_])?(\.[a-z0-9_]([a-z0-9_-]*[a-z0-9_])?)+$/.test(d)) {
			if (!seen[d]) { seen[d] = 1; good.push(d); }
		} else bad.push(t);
	});
	return { good: good, bad: bad };
}

/* ---------- rendering ---------- */
var GROUPS = [
	['home', 'Overview', [['dash', 'Dashboard']]],
	['family', 'Family', [['dev', 'Devices'], ['sched', 'Schedules'], ['ss', 'Safe Search']]],
	['block', 'Blocking', [['svc', 'Services'], ['lists', 'Block lists'], ['deny', 'Denylist'], ['allow', 'Allowlist'], ['wc', 'Wildcard']]],
	['insight', 'Insights', [['act', 'Activity'], ['log', 'Live log']]],
	['sys', 'System', [['health', 'Health'], ['divx', 'Diversion'], ['upd', 'Backup & update']]]
];
DV.lastIn = {};
function groupOf(t) { for (var i = 0; i < GROUPS.length; i++) for (var j = 0; j < GROUPS[i][2].length; j++) if (GROUPS[i][2][j][0] === t) return GROUPS[i]; return GROUPS[0]; }
function subTabs(g) {
	var t = g[2];
	if (DV.st && DV.st.lists && !DV.st.lists.wc.path) t = t.filter(function (x) { return x[0] !== 'wc'; });
	return t;
}
function tabs() {
	var cur = groupOf(DV.tab), h = '<div class="tabs" role="tablist" aria-label="DivUI sections" onkeydown="tabKey(event)">';
	GROUPS.forEach(function (g) {
		var on = g === cur;
		h += '<button type="button" role="tab" class="tab' + (on ? ' on' : '') + '" aria-selected="' + on + '" tabindex="' + (on ? 0 : -1) + '" data-act="group" data-group="' + g[0] + '">' + g[1] + '</button>';
	});
	h += '</div>';
	var st = subTabs(cur);
	if (st.length > 1) {
		h += '<div class="subtabs" role="tablist" aria-label="' + cur[1] + '" onkeydown="tabKey(event)">';
		st.forEach(function (x) {
			var on = x[0] === DV.tab;
			h += '<button type="button" role="tab" class="stab' + (on ? ' on' : '') + '" aria-selected="' + on + '" tabindex="' + (on ? 0 : -1) + '" data-act="tab" data-tab="' + x[0] + '">' + esc(x[1]) + '</button>';
		});
		h += '</div>';
	}
	return h;
}
// arrow keys move between tabs (WAI-ARIA tab pattern)
function tabKey(e) {
	var k = e.key, list = e.currentTarget, bs = [].slice.call(list.querySelectorAll('[role=tab]')), i = bs.indexOf(document.activeElement);
	if (i < 0) return;
	var n = k === 'ArrowRight' ? i + 1 : k === 'ArrowLeft' ? i - 1 : k === 'Home' ? 0 : k === 'End' ? bs.length - 1 : -1;
	if (n < 0 && k !== 'ArrowLeft') return;
	e.preventDefault();
	n = (n + bs.length) % bs.length;
	bs[n].click();
	setTimeout(function () { var x = document.querySelector('#dv [role=tablist] [aria-selected=true][data-' + (bs[n].hasAttribute('data-group') ? 'group' : 'tab') + ']'); if (x) x.focus(); }, 0);
}
function goGroup(gid) {
	var g = GROUPS.filter(function (x) { return x[0] === gid; })[0] || GROUPS[0];
	var st = subTabs(g), t = DV.lastIn[gid] && st.some(function (x) { return x[0] === DV.lastIn[gid]; }) ? DV.lastIn[gid] : st[0][0];
	go(t);
}
function tabFromHash() {
	var h = (location.hash || '').replace('#', ''), ok = false;
	GROUPS.forEach(function (g) { g[2].forEach(function (x) { if (x[0] === h) ok = true; }); });
	return ok ? h : 'dash';
}
window.addEventListener('hashchange', function () { var t = tabFromHash(); if (t !== DV.tab) go(t); });
function schDirty() {
	if (!DV.schEdit || !DV.sched) return false;
	var a = DV.sched.items.map(function (x) { return [x.id, x.name.replace(/_/g, ' '), x.days, x.start, x.end, !!x.on, x.svcs || ''].join('|'); });
	var b = DV.schEdit.map(function (x) { return [x.id, x.name, x.days, x.start, x.end, !!x.on, x.svcs.join('+')].join('|'); });
	return a.join('\n') !== b.join('\n');
}
function go(t) {
	if (DV.tab === 'sched' && t !== 'sched' && schDirty()) {
		ask('You have unsaved schedule changes. Leave without saving? (They stay here until you reload the page.)', { ok: 'Leave', danger: 1 }).then(function (o) { if (o) goNow(t); });
		return;
	}
	if (DV.tab === 'dev' && t !== 'dev' && DV.devSel && DV.devSel.dirty) {
		ask('You have unsaved changes to people and devices. Leave without saving?', { ok: 'Leave', danger: 1 }).then(function (o) { if (o) { DV.devSel = null; goNow(t); } });
		return;
	}
	if (DV.tab === 'svc' && t !== 'svc' && svcDirty()) {
		ask('You have unsaved service changes. Leave without saving?', { ok: 'Leave', danger: 1 }).then(function (o) { if (o) { DV.svcSel = null; goNow(t); } });
		return;
	}
	goNow(t);
}
function goNow(t) {
	var prev = DV.tab;
	if (DV.tab === 'svc' && t !== 'svc') DV.svcSel = null;
	if (prev !== t) touchedClear();
	DV.tab = t; DV.sel = {}; DV.lastIn[groupOf(t)[0]] = t;
	if (location.hash !== '#' + t) { try { history.replaceState(null, '', '#' + t); } catch (e) { location.hash = t; } }
	render();
	if (t === 'act' && DV.st && DV.st.log_on && !DV.stats) loadStats();
	if (t === 'lists') loadSources();
	if (t === 'svc' || t === 'sched') loadServices();
	if (t === 'sched') loadSched();
	if (t === 'log') { loadDevices(); loadLog(); }
	if (t === 'dev' && prev !== 'dev') run('refresh', '-', '-', null);
	if (t === 'health' && !DV.health) runHealth();
	if (t === 'upd') loadBackups();
	if (t === 'divx') run('refresh', '-', '-', null);
	if (t === 'dash') loadReport();
	if (t === 'act' && !DV.devs) loadDevices();
	if (t !== 'log') stopLive();
}

// redraw without losing the keyboard position or the scroll position
function focusKey(n) {
	if (!n || !el('dv-body').contains(n)) return null;
	if (n.id) return { id: n.id };
	var all = el('dv-body').querySelectorAll('button,input,select,textarea,a[href],[tabindex]');
	for (var i = 0; i < all.length; i++) if (all[i] === n) return { i: i, tag: n.tagName, act: n.getAttribute('data-act') };
	return null;
}
function focusRestore(k) {
	if (!k) return;
	var n = k.id ? el(k.id) : el('dv-body').querySelectorAll('button,input,select,textarea,a[href],[tabindex]')[k.i];
	if (n && (k.id || n.tagName === k.tag)) try { n.focus({ preventScroll: true }); } catch (e) {}
}
function render() {
	var fk = focusKey(document.activeElement), sx = window.pageXOffset, sy = window.pageYOffset;
	renderNow();
	focusRestore(fk);
	if (window.pageYOffset !== sy) window.scrollTo(sx, sy);
}
DV.touched = {};
document.addEventListener('input', touch, true); document.addEventListener('change', touch, true);
function touch(e) {
	var t = e.target;
	if (!t || !t.id || !t.closest || !t.closest('#dv-body') || t.hasAttribute('onchange') || t.hasAttribute('oninput')) return;
	DV.touched[t.id] = t.type === 'checkbox' || t.type === 'radio' ? { c: t.checked } : { v: t.value };
}
function touchedRestore() {
	Object.keys(DV.touched).forEach(function (id) {
		var t = el(id), x = DV.touched[id]; if (!t) return;
		if ('c' in x) t.checked = x.c; else if (t.value !== x.v) t.value = x.v;
	});
}
function touchedClear(prefix) { Object.keys(DV.touched).forEach(function (k) { if (!prefix || k.indexOf(prefix) === 0) delete DV.touched[k]; }); }
function renderNow() {
	var s = DV.st, h = '';
	h += tabs();
	if (!s) { el('dv-body').innerHTML = h + '<div class="muted">Loading…</div>'; return; }
	if (s.broken) { el('dv-body').innerHTML = h + '<div class="box"><h3>DivUI hit a problem</h3>DivUI could not read the router\'s status. Blocking keeps working. Press <b>Health</b> or send the router log (<span class="mono">grep divui /tmp/syslog.log</span>) so it can be fixed.</div>'; return; }
	if (DV.tab === 'dash') h += alertBar(s) + statusHero(s) + pauseBar(s) + viewDash(s);
	else if (DV.tab === 'act') h += viewAct(s);
	else if (DV.tab === 'lists') h += viewSources();
	else if (DV.tab === 'svc') h += viewServices();
	else if (DV.tab === 'sched') h += viewSched();
	else if (DV.tab === 'ss') h += viewSS(s);
	else if (DV.tab === 'log') h += viewLog();
	else if (DV.tab === 'dev') h += viewDevices(s);
	else if (DV.tab === 'health') h += viewHealth();
	else if (DV.tab === 'upd') h += viewUpdate(s);
	else if (DV.tab === 'divx') h += viewDiversion(s);
	else h += viewList(DV.tab, s);
	el('dv-body').innerHTML = h;
	touchedRestore();
	if (LISTS[DV.tab]) drawItems(DV.tab);
	lockBtns();
	var sub = el('dv-sub');
	if (sub) sub.textContent = 'Diversion ' + (s.div.version || '') + ' · DivUI ' + s.addon + ' · updated ' + s.time;
}

function card(k, v, cls, tone) { return '<div class="card' + (tone ? ' t-' + tone : '') + '"><div class="k">' + k + '</div><div class="v ' + (cls || '') + '">' + v + '</div></div>'; }
function statusHero(s) {
	var c = s.counts || {}, paused = (+s.paused || 0) > 0, on = s.div.active && s.dns.running && !paused;
	var prof = 0; (DV.devs || []).forEach(function (d) { if (d.prof) prof++; });
	var word = !s.div.installed ? 'Diversion not found' : !s.dns.running ? 'DNS is stopped' : paused ? 'Blocking paused' : s.div.active ? 'Protected' : 'Not blocking';
	var facts = [];
	if (s.log_state !== 'off') facts.push(fmt(c.day || 0) + ' blocked today');
	facts.push(fmt(s.blocking.count) + ' domains on the block list');
	if (prof) facts.push(prof + ' device' + (prof === 1 ? '' : 's') + ' with own rules');
	if (s.svc) facts.push(s.svc + ' service' + (s.svc === 1 ? '' : 's') + ' blocked');
	return '<div class="hero ' + (on ? 'ok' : (paused ? 'warn' : 'bad')) + '" role="status"><span class="dot" aria-hidden="true"></span><div><div class="hero-w">' + word + '</div><div class="hero-f">' + facts.join(' · ') + '</div></div></div>';
}
function viewDash(s) {
	var h = '';
	if (!s.div.installed) h += '<div class="msg bad db">Diversion was not found at ' + esc(s.div.dir) + '. Is the USB drive mounted and Diversion installed?</div>';
	h += divNote(s);
	h += kidCards(s);
	h += countCards(s);
	h += reportBox();
	h += testBox(true);
	h += '<div class="box"><h3>Actions</h3><div class="row">';
	h += '<button class="btn" onclick="run(\'refresh\',\'-\',\'-\',\'Refreshing…\')">Refresh</button>';
	h += '<button class="btn" onclick="run(\'apply\',\'-\',\'-\',\'Restarting DNS…\')">Restart DNS</button>';
	if (s.rebuild) h += '<button class="btn" onclick="ask(\'Run Diversion\\\'s blocking list update now?\').then(function(o){if(o)run(\'rebuild\',\'-\',\'-\',\'Starting list update…\')})">Update Blocking List</button>';
	h += '</div><div class="muted mt2">Restart DNS reloads all lists. Update Blocking List runs Diversion\'s own scheduled update. More numbers are in System › Health.</div></div>';
	return h;
}
// one card per person: are they online, what is on for them now, and quick controls
var KOFF_LEN = [[30, '30 min'], [60, '1 hr'], [120, '2 hr'], [240, '4 hr'], ['morning', 'Until 7:00 AM']];
function kidCards(s) {
	var ppl = DV.people || []; if (!ppl.length) return '';
	var bed = bedMap(s.bed_now), foc = bedMap(s.focus_now), off = bedMap(s.koff), bx = bedMap(s.bed_x);
	var h = '<div class="box"><div class="row jb fw g8"><h3 class="m0">Your family</h3><a href="#dev" class="sm" data-act="tab" data-tab="dev">Manage people</a></div><div class="kids mt2">';
	ppl.forEach(function (p) {
		var id = esc(p.id), mine = (DV.devs || []).filter(function (d) { return d.person === p.id; });
		var on = mine.filter(function (d) { return d.ip && d.ip !== '-'; }).length;
		var state, tone, act = '';
		if (off[p.id]) { state = 'Internet off until ' + clockAt(+off[p.id] * 1000); tone = 'bad'; act = '<button type="button" class="btn g" onclick="kidOff(\'' + id + '\',0)">Turn internet back on</button>'; }
		else if (bed[p.id]) { state = 'Bedtime until ' + hhmm(bed[p.id]); tone = 'bad'; act = '<button type="button" class="btn" onclick="run(\'bedx\',\'-\',\'' + id + ':30\',\'Giving 30 more minutes…\')">+30 min</button><button type="button" class="btn" onclick="run(\'bedx\',\'-\',\'' + id + ':60\',\'Giving 1 more hour…\')">+1 hr</button>'; }
		else {
			state = foc[p.id] ? 'Focus time until ' + hhmm(foc[p.id]) : (bx[p.id] ? 'Extra time until ' + clockAt(+bx[p.id] * 1000) : 'Internet on');
			tone = foc[p.id] || bx[p.id] ? 'warn' : 'ok';
			act = '<select id="ko-' + id + '" aria-label="How long to turn off internet for ' + esc(p.name) + '">' + KOFF_LEN.map(function (o) { return '<option value="' + o[0] + '">' + o[1] + '</option>'; }).join('') + '</select><button type="button" class="btn r" onclick="kidOff(\'' + id + '\',el(\'ko-' + id + '\').value)">Turn internet off</button>';
		}
		h += '<div class="kid ' + tone + '"><div class="row jb g8"><b class="kid-n">' + esc(p.name) + '</b><span class="pill ' + (p.prof || 'normal') + '">' + profName(p.prof) + '</span></div>';
		h += '<div class="kid-s">' + state + '</div>';
		h += '<div class="muted sm">' + (mine.length ? on + ' of ' + mine.length + ' device' + (mine.length === 1 ? '' : 's') + ' online' : 'No devices yet') + '</div>';
		h += '<div class="row g6 mt2 fw">' + act + '</div></div>';
	});
	return h + '</div></div>';
}
function kidOff(id, v) {
	var p = (DV.people || []).filter(function (x) { return x.id === id; })[0], nm = p ? p.name : 'this person';
	if (String(v) === '0') { run('koff', '-', id + ':0', 'Turning internet back on for ' + nm + '…'); return; }
	var lbl = v === 'morning' ? 'until 7:00 AM' : 'for ' + durWords(+v);
	ask('Turn the internet off on all of ' + nm + '\'s devices ' + lbl + '?', { ok: 'Turn off', danger: 1 }).then(function (o) {
		if (o) run('koff', '-', id + ':' + v, 'Turning internet off for ' + nm + '…');
	});
}
// the technical numbers that used to sit on the Dashboard
function sysNumbers(s) {
	var h = '<div class="box"><h3>System numbers</h3><div class="cards">';
	h += card('Ad blocking', s.div.active ? 'Active' : 'Inactive', s.div.active ? 'ok' : 'bad');
	h += card('DNS service', s.dns.running ? 'Running' : 'Stopped', s.dns.running ? 'ok' : 'bad');
	h += card('Blocked domains', fmt(s.blocking.count));
	h += card('List updated', esc(s.blocking.updated || '—'));
	h += card('Allowlist', fmt(s.lists.allow.count));
	h += card('Denylist', fmt(s.lists.deny.count));
	h += card('Wildcard', fmt(s.lists.wc.count));
	h += card('Extra block lists', fmt((s.extra || {}).exact + (s.extra || {}).wild));
	h += card('Services blocked', fmt(s.svc || 0)) + card('DNS memory', s.dns_mb ? esc(s.dns_mb) + '&nbsp;MB' : '—') + card('Safe Search', /1|2/.test(s.ss || '') ? 'On' : 'Off', /1|2/.test(s.ss || '') ? 'ok' : '') + card('Schedules active', fmt(s.sched_active || 0));
	h += '</div><details class="mt1"><summary>Files in use</summary><table class="t">';
	(s.blocking.files || []).forEach(function (f) { h += '<tr><td>Blocking</td><td class="mono" translate="no">' + esc(f) + '</td></tr>'; });
	['allow', 'deny', 'wc'].forEach(function (k) {
		var L = s.lists[k];
		h += '<tr><td>' + LISTS[k].name + '</td><td class="mono" translate="no">' + (L.path ? esc(L.path) + ' <span class="muted">(' + L.format + ')</span>' : '<span class="bad">not found</span>') + '</td></tr>';
	});
	return h + '</table></details></div>';
}

/* ----- Test a website / app domain ----- */
function testBox(full) {
	var h = '<div class="box"><h3>Is it blocked?</h3>';
	h += '<div class="row"><input class="in" id="dv-test-in" style="flex:1;min-width:220px" placeholder="example.com or https://example.com/page" onkeydown="if(event.key===\'Enter\')doTest()" value="' + esc(DV.testing || (DV.lastTest ? DV.lastTest.DOMAIN : '')) + '"/>';
	h += '<button class="btn g" onclick="doTest()">Test</button></div>';
	h += '<div id="dv-test-out">' + testResult() + '</div>';
	if (full) h += '<div class="muted mt3">Testing an app? Apps use many hidden domains. Open the app on your phone, then check <a href="#" onclick="go(\'act\');return false" style="color:#FFCC00">Activity → Recently blocked</a> to see what it tried to reach, and allow it from there.</div>';
	return h + '</div>';
}
function doTest() {
	var v = (el('dv-test-in').value || '').trim();
	var p = parseDomains(v);
	if (!p.good.length) { showMsg('bad', 'Enter a website like example.com'); return; }
	DV.testing = p.good[0];
	run('test', '-', p.good[0], 'Testing ' + p.good[0] + '…').then(function (st) {
		DV.testing = '';
		if (!st || !st.req.ok) return;
		return getFile('test.htm').then(function (t) {
			var r = {};
			t.split('\n').forEach(function (l) { var i = l.indexOf('|'); if (i > 0) r[l.slice(0, i)] = l.slice(i + 1); });
			DV.lastTest = r; render();
		});
	});
}
function testResult() {
	var r = DV.lastTest; if (!r) return '';
	var v = r.VERDICT, cls = v === 'BLOCKED' ? 'bad' : (v === 'NOT BLOCKED' ? 'ok' : 'warn');
	var d = r.DOMAIN, inA = DV.lists.allow.indexOf(d) >= 0, inD = DV.lists.deny.indexOf(d) >= 0;
	var h = '<div class="mt3"><div class="verdict ' + cls + '">' + esc(d) + ': ' + esc(v) + '</div>';
	h += '<table class="t">';
	h += '<tr><td>Router DNS answer</td><td class="mono">' + esc(r.ANSWER || '—') + '</td></tr>';
	h += '<tr><td>In blocking list</td><td>' + esc(r.HOSTS) + '</td></tr>';
	h += '<tr><td>In your allowlist</td><td>' + (inA ? '<span class="ok">yes</span>' : 'no') + '</td></tr>';
	h += '<tr><td>In your denylist</td><td>' + (inD ? '<span class="bad">yes</span>' : 'no') + '</td></tr>';
	h += '<tr><td>Wildcard match</td><td>' + esc(r.WC) + '</td></tr>';
	h += '<tr><td>In block lists</td><td>' + esc(r.LISTS || 'no') + '</td></tr>';
	h += '<tr><td>Blocked service</td><td>' + esc(r.SERVICES || 'no') + '</td></tr>';
	h += '</table><div class="row mt3">';
	h += inA ? '<button class="btn" onclick="quick(\'remove\',\'allow\')">Remove from allowlist</button>'
		: '<button class="btn g" onclick="quick(\'add\',\'allow\')">✓ Allow (whitelist)</button>';
	h += inD ? '<button class="btn" onclick="quick(\'remove\',\'deny\')">Remove from denylist</button>'
		: '<button class="btn r" onclick="quick(\'add\',\'deny\')">⛔ Block (blacklist)</button>';
	h += '<button class="btn" onclick="quick(\'add\',\'wc\')">Block + all subdomains</button>';
	h += '</div><div class="muted mt1">Devices may cache DNS for a few minutes. If a change doesn\'t show, turn Wi-Fi off and on, or clear the browser cache.</div></div>';
	return h;
}
function quick(op, list) {
	var d = DV.lastTest && DV.lastTest.DOMAIN; if (!d) return;
	editList(op, list, [d]).then(function () { if (list !== 'wc') setTimeout(function () { el('dv-test-in').value = d; doTest(); }, 300); });
}

/* ----- List editor ----- */
function viewList(k, s) {
	var L = LISTS[k], info = s.lists[k], h = '';
	h += testBox(false);
	h += '<div class="box"><h3>' + L.name + ' <span class="muted fwn">(' + fmt(info.count) + ')</span></h3>';
	h += '<div class="muted mb2">' + L.help + '</div>';
	if (!info.path) return h + '<div class="bad">This list file was not found on the router.</div></div>';
	h += '<textarea id="dv-add" placeholder="Add domains: one per line, or paste a list. URLs, *.domain and 0.0.0.0 lines are cleaned up for you."></textarea>';
	h += '<div class="row mt1"><button class="btn g" onclick="addFromBox(\'' + k + '\')">Add to ' + L.name + '</button>';
	h += '<span class="f1"></span><button class="btn" onclick="download(\'' + k + '\')">Download</button></div></div>';
	h += '<div class="box"><div class="row"><input class="in" id="dv-q" placeholder="Search…" oninput="drawItems(\'' + k + '\')" style="flex:1"/>';
	h += '<button class="btn s" onclick="selAll(\'' + k + '\')">Select shown</button>';
	h += '<button class="btn s r" onclick="removeSel(\'' + k + '\')">Remove selected</button></div>';
	h += '<div class="list" id="dv-items"></div><div class="muted mt1" id="dv-shown"></div></div>';
	return h;
}
function shown(k) {
	var q = ((el('dv-q') || {}).value || '').toLowerCase().trim();
	return DV.lists[k].filter(function (d) { return !q || d.indexOf(q) >= 0; });
}
function drawItems(k) {
	var box = el('dv-items'); if (!box) return;
	var arr = shown(k), max = 1500, h = '';
	if (!arr.length) h = '<div class="it muted">' + (DV.lists[k].length ? 'No matches' : 'This list is empty') + '</div>';
	arr.slice(0, max).forEach(function (d) {
		h += '<div class="it"><input type="checkbox" ' + (DV.sel[d] ? 'checked ' : '') + 'onchange="DV.sel[\'' + jq(d) + '\']=this.checked"/>' +
			'<span class="d">' + esc(d) + '</span>' +
			'<button class="btn s" onclick="testThis(\'' + jq(d) + '\')">Test</button>' +
			'<button class="btn s r" onclick="editList(\'remove\',\'' + k + '\',[\'' + jq(d) + '\'])">✕</button></div>';
	});
	box.innerHTML = h;
	el('dv-shown').textContent = arr.length > max ? 'Showing first ' + max + ' of ' + fmt(arr.length) + '. Use search to narrow down.' : '';
}
function testThis(d) { el('dv-test-in').value = d; doTest(); window.scrollTo(0, 0); }
function addFromBox(k) {
	var p = parseDomains(el('dv-add').value);
	if (!p.good.length) { showMsg('bad', 'No valid domains found.'); return; }
	if (p.bad.length) { ask(p.bad.length + ' item(s) are not valid domains and will be skipped:\n' + p.bad.slice(0, 8).join('\n'), { ok: 'Add the rest' }).then(function (o) { if (o) editList('add', k, p.good); }); return; }
	editList('add', k, p.good);
}
function selAll(k) { shown(k).forEach(function (d) { DV.sel[d] = true; }); drawItems(k); }
function removeSel(k) {
	var arr = DV.lists[k].filter(function (d) { return DV.sel[d]; });
	if (!arr.length) { showMsg('bad', 'Nothing selected.'); return; }
	ask('Remove ' + arr.length + ' domain(s) from the ' + LISTS[k].name + '?', { ok: 'Remove', danger: 1 }).then(function (o) { if (o) editList('remove', k, arr); });
}
function download(k) {
	var a = document.createElement('a');
	a.href = URL.createObjectURL(new Blob([DV.lists[k].join('\n') + '\n'], { type: 'text/plain' }));
	a.download = 'diversion-' + k + '.txt'; document.body.appendChild(a); a.click(); a.remove();
}

/* ----- Activity ----- */
function loadStats() {
	return run('stats', '-', '-', 'Reading DNS log…').then(function (st) {
		if (!st || !st.req.ok) return;
		return getFile('stats.htm').then(function (t) {
			var S = { Q: 0, B: 0, D: [], R: [], C: [] };
			t.split('\n').forEach(function (l) {
				var p = l.split('|');
				if (p[0] === 'Q' || p[0] === 'B') S[p[0]] = +p[1];
				else if (S[p[0]]) S[p[0]].push(p.slice(1));
			});
			DV.stats = S; render();
		});
	});
}
function actRow(d, n) {
	var inA = DV.lists.allow.indexOf(d) >= 0;
	return '<tr><td class="mono">' + esc(d) + '</td>' + (n != null ? '<td class="n">' + esc(n) + '</td>' : '') +
		'<td style="width:112px;text-align:right">' + (inA ? '<span class="ok">allowed</span>' :
		'<button class="btn s" onclick="testThis2(\'' + jq(d) + '\')">Test</button> <button class="btn s g" onclick="editList(\'add\',\'allow\',[\'' + jq(d) + '\'])">Allow</button>') + '</td></tr>';
}
function testThis2(d) { DV.tab = 'dash'; render(); el('dv-test-in').value = d; window.scrollTo(0, 0); doTest(); }
function viewAct(s) {
	var top = topSitesBox();
	if (!s.log_on) return top + logBar(s) + '<div class="muted">The rest of Activity needs the full query log. Turn it on for an hour, use the internet for a few minutes, then come back.</div>';
	var S = DV.stats, h = top + '<div class="row mb3"><button class="btn" onclick="loadStats()">Refresh activity</button><span class="muted">From the last 30,000 log lines</span></div>';
	if (!S) return h + '<div class="muted">Loading…</div>';
	var pct = S.Q ? Math.round(S.B * 100 / S.Q) : 0;
	h += '<div class="cards">' + card('DNS queries', fmt(S.Q)) + card('Blocked', fmt(S.B), 'bad') + card('Blocked %', pct + '%') + card('Busiest device', esc(devName((S.C[0] || [])[1] || '—'))) + '</div>';
	h += '<div class="two"><div class="box"><h3>Recently blocked</h3><div class="muted mb1">Newest first. If an app or site broke, its domain is probably near the top.</div><table class="t">';
	S.R.forEach(function (r) { h += actRow(r[1]); });
	if (!S.R.length) h += '<tr><td class="muted">Nothing blocked yet</td></tr>';
	h += '</table></div><div class="box"><h3>Most blocked</h3><table class="t">';
	S.D.forEach(function (r) { h += actRow(r[1], fmt(+r[0])); });
	h += '</table></div></div>';
	h += '<div class="box"><h3>Busiest devices</h3><table class="t">';
	S.C.forEach(function (r) { h += '<tr><td>' + devLabel(r[1]) + '</td><td class="n">' + fmt(+r[0]) + '</td><td style="width:90px;text-align:right"><button class="btn s" onclick="DV.logF.ip=\'' + jq(r[1]) + '\';go(\'log\')">View log</button></td></tr>'; });
	return h + '</table></div>';
}


/* ----- Block lists (curated sources) ----- */
var CATS = ['Ads & trackers', 'Security', 'Device tracking', 'Content filters', 'Allowlists', 'Custom lists'];
function fetchSources() {
	return getFile('sources.htm').then(function (t) { DV.src = JSON.parse(t); }).catch(function () {});
}
function loadSources() {
	return fetchSources().then(function () { render(); if (DV.src && DV.src.updating) watchJob(); });
}
function watchJob() {
	if (DV.watching) return; DV.watching = true;
	(function tick() {
		Promise.all([fetchSources(), getFile('srclog.htm').then(function (t) { DV.srclog = t; }).catch(function () {})]).then(function () {
			if (DV.tab === 'lists') render();
			if (DV.src && DV.src.updating) setTimeout(tick, 2000);
			else {
				DV.watching = false;
				send('refresh', '-', '-').then(function () { return Promise.all([loadLists(), fetchServices()]); }).then(function () { showMsg('ok', 'Block lists are up to date.'); render(); }).catch(function () {});
			}
		});
	})();
}
function srcCmd(op, list, items, text) {
	return run(op, list, items, text).then(function (st) { if (st && st.req.ok) setTimeout(watchJob, 800); });
}
function toggleSrc(id, on) {
	var x = (DV.src.sources || []).filter(function (s) { return s.id === id; })[0];
	if (on && x && /^hz_(light|promini|multi|pro)$/.test(id)) {
		var other = DV.src.sources.filter(function (s) { return s.on && s.id !== id && /^hz_(light|promini|multi|pro)$/.test(s.id); });
		if (other.length) {
			ask('HaGeZi tiers overlap. ' + other.map(function (o) { return o.name; }).join(', ') + ' is already on. Turn this one on anyway?', { ok: 'Turn on' }).then(function (o) {
				if (o) srcCmd('src_on', '-', id, 'Turning on ' + (x ? x.name : id) + '…'); else render();
			});
			return;
		}
	}
	srcCmd(on ? 'src_on' : 'src_off', '-', id, (on ? 'Turning on ' : 'Turning off ') + (x ? x.name : id) + '…');
}
function viewSources() {
	var S = DV.src, h = '';
	if (!S) return '<div class="muted">Loading…</div>';
	if (!S.data_ok) h += '<div class="msg bad db">The USB drive is not mounted, so block lists can\'t be stored.</div>';
	var t = (S.totals || '0|0').split('|'), ex = +t[0] || 0, wi = +t[1] || 0;
	var load = Math.round((ex / 400000 + wi / 150000) * 100), col = load < 60 ? '#2E9E5B' : (load < 90 ? '#D9A520' : '#C2554F');
	h += '<div class="box"><h3>Extra block lists</h3>';
	h += '<div class="row jb"><div>' + fmt(ex) + ' exact domains · ' + fmt(wi) + ' wildcard rules</div><div class="muted">Router load ' + load + '%</div></div>';
	h += '<div class="gauge"><div style="width:' + Math.min(load, 100) + '%;background:' + col + '"></div></div>';
	h += '<div class="muted">Rough guide for an RT-AC87U. Stay in the green. Wildcard rules use more memory than exact domains. These lists add to Diversion\'s own blocking list.</div>';
	var st = DV.st || {}, L = (st.lean || '').split('|'), leanOn = st.lean_on !== false;
	h += '<div class="src" style="margin-top:8px;border-top:1px solid #3A474B;padding-top:10px"><label class="sw"><input type="checkbox"' + (leanOn ? ' checked' : '') + (S.updating ? ' disabled' : '') + ' onchange="srcCmd(\'lean\',\'-\',this.checked?\'on\':\'off\',\'Rebuilding lists…\')"/><span></span></label>';
	h += '<div class="bd"><div class="nm">Lean mode <span class="badge rec">saves memory</span></div><div class="muted">Skips rules that would have no effect: domains Diversion already blocks, and subdomains already covered by a broader rule.</div>';
	if (L.length >= 6 && leanOn) {
		var before = (+L[0] || 0) + (+L[1] || 0), after = (+L[2] || 0) + (+L[3] || 0), cut = before - after;
		h += '<div style="font-size:12px;margin-top:3px"><span class="ok">' + fmt(cut) + ' duplicate rules skipped</span> (' + fmt(+L[4] || 0) + ' already in Diversion, ' + fmt(+L[5] || 0) + ' under a broader rule) · ' + fmt(before) + ' → ' + fmt(after) + (before ? ' (' + Math.round(cut * 100 / before) + '% smaller)' : '') + '</div>';
	}
	if (st.dns_mb) h += '<div style="font-size:12px;margin-top:2px" class="muted">DNS server memory now: ' + esc(st.dns_mb) + ' MB</div>';
	h += '</div></div>';
	h += '<div class="row mt3"><button class="btn g" onclick="srcCmd(\'src_update\',\'-\',\'-\',\'Starting update…\')"' + (S.updating ? ' disabled' : '') + '>Update all now</button>';
	h += '<span class="muted" style="margin-left:8px">Automatic updates</span><select class="in" onchange="run(\'src_sched\',\'-\',this.value,\'Saving…\')">';
	['daily', 'weekly', 'off'].forEach(function (o) { h += '<option value="' + o + '"' + (S.schedule === o ? ' selected' : '') + '>' + { daily: 'Daily (4:40 am)', weekly: 'Weekly (Sunday)', off: 'Off' }[o] + '</option>'; });
	h += '</select></div>';
	if (S.updating || DV.srclog) h += '<pre style="margin-top:10px;max-height:150px;overflow:auto">' + (S.updating ? 'Working…\n' : '') + esc(DV.srclog || '') + '</pre>';
	h += '</div>';
	CATS.forEach(function (c) {
		var items = (S.sources || []).filter(function (s) { return s.cat === c; });
		if (!items.length && c !== 'Custom lists') return;
		h += '<div class="box"><h3>' + esc(c) + '</h3>';
		if (c === 'Allowlists') h += '<div class="muted" style="margin-bottom:4px">Domains from these lists are copied into your Diversion allowlist, and taken out again when you turn a list off.</div>';
		items.forEach(function (x) {
			var st = '';
			if (x.on || x.count) {
				st = x.count ? fmt(x.count) + ' domains' + (x.updated ? ' · updated ' + esc(x.updated) : '') : 'Not downloaded yet';
				if (!x.ok) st = '<span class="bad">' + esc(x.msg) + '</span>' + (x.count ? ' · using last good copy (' + fmt(x.count) + ')' : '');
				else if (/certificate/.test(x.msg)) st += ' <span class="warn">· certificate not checked</span>';
			}
			h += '<div class="src"><label class="sw"><input type="checkbox"' + (x.on ? ' checked' : '') + (S.updating || DV.busy ? ' disabled' : '') + ' onchange="toggleSrc(\'' + x.id + '\',this.checked)"/><span></span></label>';
			h += '<div class="bd"><div class="nm">' + esc(x.name) + (x.rec ? '<span class="badge rec">Recommended</span>' : '') + (x.type === 'allow' ? '<span class="badge al">Allowlist</span>' : '') + (x.kind === 'wild' ? '<span class="badge w">Wildcard</span>' : '') + (x.size && x.size !== '?' ? '<span class="badge">~' + esc(x.size) + '</span>' : '') + '</div>';
			h += '<div class="muted">' + esc(x.desc) + '</div>' + (st ? '<div style="font-size:12px;margin-top:3px">' + st + '</div>' : '') + '</div>';
			if (/^c\d/.test(x.id)) h += '<button class="btn s r" onclick="ask(\'Delete this list?\',{danger:1,ok:\'Delete\'}).then(function(o){if(o)srcCmd(\'src_del\',\'-\',\'' + x.id + '\',\'Deleting…\')})">Delete</button>';
			h += '</div>';
		});
		if (c === 'Custom lists') {
			if (!items.length) h += '<div class="muted">Add any list by URL. Hosts files, plain domain lists and AdGuard-style lists all work.</div>';
			h += '<div class="row mt3"><input class="in" id="cl-name" placeholder="Name" style="width:130px"/><input class="in" id="cl-url" placeholder="https://… list URL" style="flex:1;min-width:200px"/></div>';
			h += '<div class="row mt1"><select class="in" id="cl-type"><option value="block">Block these domains</option><option value="allow">Allow these domains</option></select>';
			h += '<select class="in" id="cl-kind"><option value="exact">Exact domains</option><option value="wild">Wildcard (domain + subdomains)</option></select>';
			h += '<button class="btn g" onclick="addCustom()">Add list</button></div>';
		}
		h += '</div>';
	});
	return h;
}
function addCustom() {
	var n = el('cl-name').value.trim(), u = el('cl-url').value.trim();
	if (!/^https?:\/\/\S+$/.test(u)) { showMsg('bad', 'Enter a full URL starting with https://'); return; }
	srcCmd('src_add', el('cl-type').value, el('cl-kind').value + ',' + encodeURIComponent(n || 'Custom list') + ',' + encodeURIComponent(u), 'Adding list…');
}


/* ----- Service blocking ----- */
var SVC_CATS = ['Social media', 'Messaging & calls', 'Video & streaming', 'Music & audio', 'Gaming', 'Dating', 'Adult content', 'Shopping', 'Gambling', 'VPN & proxy', 'File sharing'];
function fetchServices() {
	return getFile('services.htm').then(function (t) { DV.svc = JSON.parse(t); DV.svcErr = ''; })
		.catch(function (e) { DV.svcErr = (e && e.message) || 'unknown error'; });
}
function loadServices() {
	return fetchServices().then(function () { if (!DV.svcSel) svcReset(); render(); });
}
function svcReset() {
	DV.svcSel = {};
	((DV.svc && DV.svc.on) || []).forEach(function (id) { DV.svcSel[id] = true; });
}
function svcSaved(id) { return ((DV.svc && DV.svc.on) || []).indexOf(id) >= 0; }
function svcDirty() {
	if (!DV.svc || !DV.svcSel) return false;
	return (DV.svc.services || []).some(function (x) { return !!DV.svcSel[x.id] !== svcSaved(x.id); });
}
function svcShown() {
	var q = ((el('svq') || {}).value || DV.svcQ || '').toLowerCase().trim(), f = DV.svcF || 'all';
	return (DV.svc.services || []).filter(function (x) {
		if (q && x.name.toLowerCase().indexOf(q) < 0 && x.cat.toLowerCase().indexOf(q) < 0) return false;
		if (f === 'on' && !DV.svcSel[x.id]) return false;
		if (f === 'off' && DV.svcSel[x.id]) return false;
		return true;
	});
}
function viewServices() {
	var S = DV.svc;
	if (!S && DV.svcErr) return '<div class="msg bad db">The router has not produced the service list yet (' + esc(DV.svcErr) + '). Tap Refresh on the Dashboard, then come back. If this keeps happening, run <span class="mono">sh /jffs/addons/divui/divui.sh status</span> over SSH and send the output.</div>';
	if (!S) return '<div class="muted">Loading…</div>';
	if (!DV.svcSel) svcReset();
	var nOn = (S.services || []).filter(function (x) { return DV.svcSel[x.id]; }).length, dirty = svcDirty();
	var h = '<div class="svbar"><div class="row">';
	h += '<input class="in" id="svq" placeholder="Search services…" value="' + esc(DV.svcQ || '') + '" oninput="DV.svcQ=this.value;svcDraw()" style="flex:1;min-width:160px"/>';
	h += '<select class="in" onchange="DV.svcF=this.value;svcDraw()">';
	[['all', 'All services'], ['on', 'Blocked'], ['off', 'Not blocked']].forEach(function (o) { h += '<option value="' + o[0] + '"' + ((DV.svcF || 'all') === o[0] ? ' selected' : '') + '>' + o[1] + '</option>'; });
	h += '</select>';
	h += '<button class="btn" onclick="svcReset();render()"' + (dirty ? '' : ' disabled') + '>Undo changes</button>';
	h += '<button class="btn g" id="svsave" onclick="svcSave()"' + (dirty ? '' : ' disabled') + '>Save</button></div>';
	h += '<div class="muted mt1" id="svsum">' + svcSummary(nOn, dirty) + '</div></div>';
	if ((S.conflicts || []).length) {
		h += '<div class="msg info db">These allowlist entries keep parts of blocked services working: ' + S.conflicts.map(esc).join(', ') + '. Remove them in the Allowlist tab if you want the block to be complete.</div>';
	}
	h += '<div id="svbody"></div>';
	h += '<div class="row" style="justify-content:flex-end;margin:4px 0 8px"><button class="btn g" onclick="svcSave()"' + (dirty ? '' : ' disabled') + '>Save</button></div>';
	h += '<div class="muted">Blocking applies to every device on your network. Ticked services are blocked; untick to allow again. Items marked <span class="badge" style="background:#6B5A2A">partial</span> can only be partly blocked with DNS (tap the label for why). Turn on <b>Encrypted DNS (DoH) servers</b> in Block lists so phones can\'t bypass these blocks.</div>';
	setTimeout(svcDraw, 0);
	return h;
}
function svcSummary(nOn, dirty) {
	return '<b>' + nOn + '</b> of ' + (DV.svc.services || []).length + ' services ticked · ' + fmt(DV.svc.rules) + ' domain rules active' + (dirty ? ' · <span class="warn">unsaved changes</span>' : '');
}
function svcDraw() {
	var box = el('svbody'); if (!box || !DV.svc) return;
	var items = svcShown(), h = '';
	SVC_CATS.forEach(function (c) {
		var list = items.filter(function (x) { return x.cat === c; });
		if (!list.length) return;
		var all = (DV.svc.services || []).filter(function (x) { return x.cat === c; });
		var on = all.filter(function (x) { return DV.svcSel[x.id]; }).length;
		h += '<div class="box"><div class="svhd"><h3 class="m0">' + esc(c) + ' <span class="muted fwn">(' + on + '/' + all.length + ' blocked)</span></h3>';
		h += '<span class="row g6"><button type="button" class="btn s r" onclick="svcCat(\'' + jq(c) + '\',true)">Block all</button><button type="button" class="btn s" onclick="svcCat(\'' + jq(c) + '\',false)">Allow all</button></span></div><div class="svgrid">';
		list.forEach(function (x) {
			var sel = !!DV.svcSel[x.id], chg = sel !== svcSaved(x.id);
			var tag = '';
			if (x.flag === 'partial') tag = '<button type="button" class="p" data-act="note" data-note="' + esc(x.note) + '" aria-label="About partial blocking: ' + esc(x.note) + '">partial</button>';
			else if (/^list:/.test(x.flag)) tag = '<button type="button" class="l" data-act="note" data-note="' + esc(x.note) + '" aria-label="About this list: ' + esc(x.note) + '">list</button>';
			else if (x.note) tag = '<button type="button" class="l" data-act="note" data-note="' + esc(x.note) + '" aria-label="Note: ' + esc(x.note) + '">i</button>';
			h += '<label class="svit' + (sel ? ' on' : '') + (chg ? ' chg' : '') + '" title="' + esc(x.n ? x.n + ' domains' : x.note) + '"><input type="checkbox"' + (sel ? ' checked' : '') + ' onchange="svcTick(\'' + x.id + '\',this.checked)"/><span class="nm2">' + esc(x.name) + '</span>' + tag + '</label>';
		});
		h += '</div></div>';
	});
	if (!h) h = '<div class="box muted">No services match.</div>';
	box.innerHTML = h;
	svcBar();
}
function svcBar() {
	var dirty = svcDirty(), nOn = (DV.svc.services || []).filter(function (x) { return DV.svcSel[x.id]; }).length;
	var sum = el('svsum'); if (sum) sum.innerHTML = svcSummary(nOn, dirty);
	var bs = document.querySelectorAll('#dv .svbar .btn, #dv .row .btn.g');
	for (var i = 0; i < bs.length; i++) if (/Save|Undo/.test(bs[i].textContent)) bs[i].disabled = !dirty || DV.busy;
}
function svcTick(id, on) { if (on) DV.svcSel[id] = true; else delete DV.svcSel[id]; svcDraw(); }
function svcCat(c, on) {
	svcShown().forEach(function (x) { if (x.cat === c) { if (on) DV.svcSel[x.id] = true; else delete DV.svcSel[x.id]; } });
	svcDraw();
}
function svcSave() {
	if (DV.busy || !svcDirty()) return;
	var ids = Object.keys(DV.svcSel).filter(function (k) { return DV.svcSel[k]; });
	var bs = batches(ids), i = 0;
	setBusy(true, 'Saving service blocks…');
	function next() {
		if (i >= bs.length) return Promise.resolve();
		var b = bs[i++];
		return send('svc_part', '-', b.join(',')).then(next);
	}
	send('svc_begin', '-', '-').then(next).then(function () { return send('svc_commit', '-', '-'); }).then(function (st) {
		return Promise.all([fetchServices(), fetchSources(), loadLists()]).then(function () {
			setBusy(false);
			showMsg(st.req.ok ? 'ok' : 'bad', st.req.msg);
			if (st.req.ok) { svcReset(); if (/background/.test(st.req.msg)) setTimeout(watchJob, 800); }
			render();
		});
	}).catch(function (e) { setBusy(false); showMsg('bad', e.message); });
}


/* ===== 2.5: device names ===== */
DV.dev = {};
function loadDevices() {
	return getFile('devices.htm').then(function (t) {
		var m = {}, all = [];
		t.split('\n').forEach(function (l) {
			var p = l.split('|'); if (!p[0]) return;
			var d = { ip: p[0], name: p[1] || '', mac: p[2] || '', maker: p[3] || '', prof: p[4] === 'normal' ? '' : (p[4] || ''), person: p[5] || '' };
			if (p[0] !== '-') m[p[0]] = d;
			if (d.mac) all.push(d);
		});
		DV.dev = m; DV.devs = all;
		return getFile('names.htm').catch(function () { return ''; }).then(function (t) {
			t.split('\n').forEach(function (l) {
				var i = l.indexOf('|'); if (i < 0) return;
				var mac = l.slice(0, i), nm = l.slice(i + 1); try { nm = decodeURIComponent(nm); } catch (e) {}
				all.forEach(function (d) { if (d.mac === mac) { d.rname = d.name; d.name = nm; d.own = true; } });
			});
			return getFile('people.htm');
		}).then(function (t) {
			var pl = [];
			t.split('\n').forEach(function (l) {
				var p = l.split('|'); if (!p[0] || !p[1]) return;
				var nm = p[1]; try { nm = decodeURIComponent(p[1]); } catch (e) {}
				pl.push({ id: p[0], name: nm, prof: p[2] === 'normal' ? '' : (p[2] || '') });
			});
			DV.people = pl;
			return getFile('bedtime.htm').then(function (t) {
				var bd = {};
				t.split('\n').forEach(function (l) {
					var p = l.split('|'); if (!p[0] || p.length < 5) return;
					var days = {}; p[1].split('').forEach(function (d) { days[d] = 1; });
					bd[p[0]] = { on: p[4] === '1', st: p[2].slice(0, 2) + ':' + p[2].slice(2), en: p[3].slice(0, 2) + ':' + p[3].slice(2), days: days };
				});
				DV.bed = bd;
				return getFile('focus.htm').then(function (t) {
					var fo = {}, fc = null;
					t.split('\n').forEach(function (l) {
						var p = l.split('|'); if (!p[0]) return;
						if (p[0] === 'c') { if (p[2] === 'set') fc = p[1]; return; }
						if (p.length < 5) return;
						var days = {}; p[1].split('').forEach(function (d) { days[d] = 1; });
						fo[p[0]] = { on: p[4] === '1', st: p[2].slice(0, 2) + ':' + p[2].slice(2), en: p[3].slice(0, 2) + ':' + p[3].slice(2), days: days };
					});
					DV.focus = fo; DV.focusCats = fc;
				}).catch(function () { DV.focus = {}; DV.focusCats = null; });
			}).catch(function () { DV.bed = {}; });
		}).catch(function () { DV.people = []; });
	}).catch(function () {});
}
function devGuess(d) {
	if (!d) return '';
	if (d.name) return d.name;
	if (d.maker) return d.maker + ' device ' + d.mac.slice(-5).replace(':', '');
	return '';
}
function devName(ip) { var g = devGuess(DV.dev[ip]); return g || ip; }
function devLabel(ip) { var g = devGuess(DV.dev[ip]); return g ? esc(g) + ' <span class="muted">' + esc(ip) + '</span>' : esc(ip); }

/* ===== 2.5: pause ===== */
var PAUSE_QUICK = [[10, '10 min'], [30, '30 min'], [60, '1 hr']];
var PAUSE_MORE = [[120, '2 hr'], [180, '3 hr'], [240, '4 hr'], [300, '5 hr'], [360, '6 hr'], [480, '8 hr'], [720, '12 hr'], [1440, '24 hr']];
function clockAt(ms) { var d = new Date(ms); return ('0' + d.getHours()).slice(-2) + ':' + ('0' + d.getMinutes()).slice(-2); }
function durWords(min) { min = Math.max(1, Math.round(min)); var h = Math.floor(min / 60), m = min % 60; return (h ? h + ' h' : '') + (h && m ? ' ' : '') + (m ? m + ' min' : ''); }
function minsToMorning() { var n = new Date(), t = new Date(n); t.setHours(7, 0, 0, 0); if (t <= n) t.setDate(t.getDate() + 1); return Math.round((t - n) / 60000); }
function pauseGo(v, label) {
	DV.pauseMore = false;
	run('pause', '-', String(v), label === 'resume' ? 'Turning blocking back on…' : 'Pausing blocking ' + label + '…');
}
function pauseBtn(v, txt, sub) {
	var lbl = v === 'morning' ? 'until 7:00 AM' : 'for ' + txt;
	return '<button type="button" class="btn" style="min-height:36px" onclick="pauseGo(\'' + v + '\',\'' + lbl + '\')" title="Ends at ' + sub + '">' + txt + '</button>';
}
function pauseGrid() {
	var now = Date.now(), h = '<div class="pausegrid" role="group" aria-label="Pause length">';
	PAUSE_QUICK.concat(PAUSE_MORE).forEach(function (o) { h += pauseBtn(o[0], o[1], clockAt(now + o[0] * 60000)); });
	var mm = minsToMorning();
	h += '<button type="button" class="btn" style="min-height:36px;grid-column:span 2" onclick="pauseGo(\'morning\',\'until 7:00 AM\')">Until 7:00 AM <span class="muted sm">(' + durWords(mm) + ')</span></button>';
	h += '</div><div class="muted sm mt1">While paused, ads and trackers are not blocked. Strict devices keep their category blocks and Safe Search, and bedtimes still apply. Blocking turns back on by itself.</div>';
	return h;
}
function pauseBar(s) {
	var left = +s.paused || 0, h;
	if (left > 0) {
		var until = s.pause_until ? +s.pause_until * 1000 : Date.now() + left * 1000;
		h = '<div class="pausebar on" role="status"><b>Blocking is paused</b><span>until ' + clockAt(until) + ' · ' + durWords(left / 60) + ' left</span><span class="f1"></span>';
		h += '<button type="button" class="btn" aria-expanded="' + !!DV.pauseMore + '" onclick="DV.pauseMore=!DV.pauseMore;render()">' + (DV.pauseMore ? 'Close' : 'Change') + '</button>';
		h += '<button type="button" class="btn g" onclick="pauseGo(0,\'resume\')">Resume now</button></div>';
		if (DV.pauseMore) h += '<div class="box" style="margin-top:-6px">Pause again from now for:' + pauseGrid() + '</div>';
		return h;
	}
	h = '<div class="pausebar"><b>Pause blocking</b><span class="muted">for when a site or app breaks</span><span class="f1"></span>';
	var now = Date.now();
	if (!DV.pauseMore) PAUSE_QUICK.forEach(function (o) { h += pauseBtn(o[0], o[1], clockAt(now + o[0] * 60000)); });
	h += '<button type="button" class="btn" aria-expanded="' + !!DV.pauseMore + '" onclick="DV.pauseMore=!DV.pauseMore;render()">' + (DV.pauseMore ? 'Close' : 'More…') + '</button></div>';
	if (DV.pauseMore) h += '<div class="box" style="margin-top:-6px"><b>Pause for</b>' + pauseGrid() + '</div>';
	return h;
}

/* ===== 2.5: live query log ===== */
DV.logF = { ip: '', q: '', mode: '' };
function loadLog() {
	var f = DV.logF;
	return run('qlog', '-', f.ip + ',' + f.q.replace(/[^a-z0-9._-]/g, '') + ',' + f.mode, DV.live ? null : 'Reading DNS log…').then(function (st) {
		if (!st) return;
		return getFile('qlog.htm').then(function (t) { DV.qlog = t.split('\n').filter(Boolean).map(function (l) { return l.split('|'); }); render(); });
	});
}
function stopLive() { if (DV.liveT) { clearInterval(DV.liveT); DV.liveT = null; } DV.live = false; }
function toggleLive(on) {
	stopLive();
	if (on) { DV.live = true; DV.liveT = setInterval(function () { if (!DV.busy && DV.tab === 'log') loadLog(); }, 10000); }
	render();
}
function viewLog() {
	var h = '<div class="box"><div class="row">';
	h += '<select class="in" onchange="DV.logF.ip=this.value;loadLog()"><option value="">All devices</option>';
	Object.keys(DV.dev).sort(function (a, b) { return devName(a).localeCompare(devName(b)); }).forEach(function (ip) {
		if (ip === '127.0.0.1') return;
		h += '<option value="' + esc(ip) + '"' + (DV.logF.ip === ip ? ' selected' : '') + '>' + esc(devName(ip)) + (DV.dev[ip].name ? ' (' + esc(ip) + ')' : '') + '</option>';
	});
	h += '</select><input class="in" placeholder="Filter by domain…" value="' + esc(DV.logF.q) + '" onkeydown="if(event.key===\'Enter\'){DV.logF.q=this.value.toLowerCase();loadLog()}" style="flex:1;min-width:140px"/>';
	h += '<select class="in" onchange="DV.logF.mode=this.value;loadLog()">';
	[['', 'All'], ['blocked', 'Blocked'], ['allowed', 'Allowed']].forEach(function (o) { h += '<option value="' + o[0] + '"' + (DV.logF.mode === o[0] ? ' selected' : '') + '>' + o[1] + '</option>'; });
	h += '</select><button class="btn" onclick="loadLog()">Refresh</button>';
	h += '<label class="muted" style="display:flex;align-items:center;gap:4px"><input type="checkbox"' + (DV.live ? ' checked' : '') + ' onchange="toggleLive(this.checked)"/> Live (10 s)</label></div></div>';
	h += logBar(DV.st || {});
	if (DV.st && !DV.st.log_on) return h;
	if (!DV.qlog) return h + '<div class="muted">Loading…</div>';
	h += '<div class="box" style="padding:6px"><table class="t lg">';
	if (!DV.qlog.length) h += '<tr><td class="muted">No matching lookups in the recent log.</td></tr>';
	DV.qlog.forEach(function (r) {
		var tm = r[0], ip = r[1], ty = r[2], d = r[3], stt = r[4];
		var act = stt === 'blocked'
			? '<button class="btn s g" onclick="editList(\'add\',\'allow\',[\'' + jq(d) + '\'])">Allow</button>'
			: '<button class="btn s r" onclick="editList(\'add\',\'deny\',[\'' + jq(d) + '\'])">Block</button>';
		h += '<tr><td class="muted" style="width:62px">' + esc(tm) + '</td><td style="width:150px">' + devLabel(ip) + '</td><td class="mono">' + esc(d) + ' <span class="muted">' + esc(ty) + '</span></td>';
		h += '<td style="width:60px"><span class="st ' + esc(stt) + '">' + esc(stt) + '</span></td><td style="width:60px;text-align:right">' + act + '</td></tr>';
	});
	return h + '</table><div class="muted mt1">Newest first, up to 300 lookups. Device names come from the router\'s client list.</div></div>';
}

/* ===== 2.5: schedules ===== */
var DAYS = ['Su', 'Mo', 'Tu', 'We', 'Th', 'Fr', 'Sa'];
function loadSched() {
	return getFile('sched.htm').then(function (t) {
		DV.sched = JSON.parse(t);
		if (!DV.schEdit) DV.schEdit = DV.sched.items.map(function (x) { return { id: x.id, name: x.name.replace(/_/g, ' '), days: x.days, start: x.start, end: x.end, on: x.on, svcs: x.svcs ? x.svcs.split('+') : [], active: x.active }; });
		render();
	}).catch(function () { DV.sched = { items: [], active: [], now: '' }; if (!DV.schEdit) DV.schEdit = []; render(); });
}
function hhmm(v) { return v.slice(0, 2) + ':' + v.slice(2, 4); }
function svcNameById(id) { var x = ((DV.svc && DV.svc.services) || []).filter(function (s) { return s.id === id; })[0]; return x ? x.name : id; }
function viewSched() {
	if (!DV.schEdit || !DV.svc) return '<div class="muted">Loading…</div>';
	var h = '<div class="box"><div class="row jb"><div><b>Block services at set times</b><div class="muted">Router time now: ' + esc((DV.sched && DV.sched.now) || '') + '. Applies to every device. Overnight times (e.g. 22:00 to 06:00) work.</div></div>';
	h += '<div class="row"><button class="btn" onclick="schAdd()">+ Add schedule</button><button class="btn g" onclick="schSave()">Save schedules</button></div></div></div>';
	if (!DV.schEdit.length) h += '<div class="box muted">No schedules yet. Example: block Gaming and Social media on school nights from 22:00 to 06:00.</div>';
	DV.schEdit.forEach(function (x, i) {
		h += '<div class="box"><div class="row jb">';
		h += '<div class="row"><label class="sw"><input type="checkbox"' + (x.on ? ' checked' : '') + ' onchange="DV.schEdit[' + i + '].on=this.checked;render()"/><span></span></label>';
		h += '<input class="in" value="' + esc(x.name) + '" maxlength="40" onchange="DV.schEdit[' + i + '].name=this.value" style="width:200px"/>';
		if (x.active) h += '<span class="badge rec">Active now</span>';
		h += '</div><button class="btn s r" onclick="ask(\'Delete this schedule?\',{danger:1,ok:\'Delete\'}).then(function(o){if(o){DV.schEdit.splice(' + i + ',1);render()}})">Delete</button></div>';
		h += '<div style="margin:8px 0">';
		DAYS.forEach(function (d, k) { h += '<span class="day' + (x.days.indexOf(String(k)) >= 0 ? ' on' : '') + '" onclick="schDay(' + i + ',' + k + ')">' + d + '</span>'; });
		h += ' <span class="muted" style="margin:0 6px">from</span><input type="time" value="' + hhmm(x.start) + '" onchange="DV.schEdit[' + i + '].start=this.value.replace(\':\',\'\')"/>';
		h += ' <span class="muted" style="margin:0 6px">to</span><input type="time" value="' + hhmm(x.end) + '" onchange="DV.schEdit[' + i + '].end=this.value.replace(\':\',\'\')"/></div>';
		h += '<div><b>' + x.svcs.length + ' service(s):</b> <span class="muted">' + (x.svcs.length ? x.svcs.map(svcNameById).map(esc).join(', ') : 'none picked yet') + '</span> ';
		h += '<a style="color:#FFCC00;cursor:pointer;text-decoration:underline" onclick="DV.schPick=(DV.schPick===' + i + '?-1:' + i + ');render()">' + (DV.schPick === i ? 'Done' : 'Choose services') + '</a></div>';
		if (DV.schPick === i) h += schPicker(i);
		h += '</div>';
	});
	if (DV.schEdit.length) h += '<div class="row" style="justify-content:flex-end"><button class="btn g" onclick="schSave()">Save schedules</button></div>';
	return h;
}
function schPicker(i) {
	var x = DV.schEdit[i], h = '<div class="mt2 bt pt2">';
	SVC_CATS.forEach(function (c) {
		var list = (DV.svc.services || []).filter(function (s) { return s.cat === c && !/^list:/.test(s.flag); });
		if (!list.length) return;
		h += '<div class="svhd mt1"><b>' + esc(c) + '</b><span class="row g6"><button type="button" class="btn s" onclick="schCat(' + i + ',\'' + jq(c) + '\',true)">All</button><button type="button" class="btn s" onclick="schCat(' + i + ',\'' + jq(c) + '\',false)">None</button></span></div><div class="svgrid">';
		list.forEach(function (s) {
			var on = x.svcs.indexOf(s.id) >= 0;
			h += '<label class="svit' + (on ? ' on' : '') + '"><input type="checkbox"' + (on ? ' checked' : '') + ' onchange="schSvc(' + i + ',\'' + s.id + '\',this.checked)"/><span class="nm2">' + esc(s.name) + '</span></label>';
		});
		h += '</div>';
	});
	return h + '</div>';
}
function schDay(i, k) { var x = DV.schEdit[i], d = String(k); x.days = x.days.indexOf(d) >= 0 ? x.days.replace(d, '') : (x.days + d).split('').sort().join(''); render(); }
function schSvc(i, id, on) { var a = DV.schEdit[i].svcs, k = a.indexOf(id); if (on && k < 0) a.push(id); if (!on && k >= 0) a.splice(k, 1); render(); }
function schCat(i, c, on) { (DV.svc.services || []).forEach(function (s) { if (s.cat === c && !/^list:/.test(s.flag)) schSvc(i, s.id, on); }); }
function schAdd() { DV.schEdit.push({ id: 's' + String(Date.now()).slice(-7), name: 'Bedtime', days: '01234', start: '2200', end: '0600', on: true, svcs: [] }); DV.schPick = DV.schEdit.length - 1; render(); }
function schSave() {
	if (DV.busy) { waitIdle(0).then(function () { if (!DV.busy) schSave(); }); return; }
	for (var i = 0; i < DV.schEdit.length; i++) {
		var x = DV.schEdit[i];
		if (!x.days) { showMsg('bad', '"' + x.name + '" has no days picked.'); return; }
		if (x.start === x.end) { showMsg('bad', '"' + x.name + '" starts and ends at the same time.'); return; }
	}
	var payload = DV.schEdit.map(function (x) {
		return [x.id, (x.name || 'Schedule').replace(/[^A-Za-z0-9 _-]/g, '').replace(/ /g, '_'), x.days, x.start, x.end, x.on ? '1' : '0', x.svcs.join('+')].join('~');
	}).join('^');
	var parts = [], k;
	for (k = 0; k < payload.length; k += 1400) parts.push(payload.substr(k, 1400));
	setBusy(true, 'Saving schedules…');
	var i2 = 0;
	function next() { if (i2 >= parts.length) return Promise.resolve(); return send('sch_part', '-', parts[i2++]).then(next); }
	send('sch_begin', '-', '-').then(next).then(function () { return send('sch_commit', '-', '-'); }).then(function (st) {
		DV.schEdit = null;
		return Promise.all([loadSched(), fetchServices()]).then(function () { setBusy(false); showMsg(st.req.ok ? 'ok' : 'bad', st.req.msg); render(); });
	}).catch(function (e) { setBusy(false); showMsg('bad', e.message); });
}

/* ===== 2.5: Safe Search ===== */
function viewSS(s) {
	var v = (s.ss || '').split(''), g = v[0] === '1', y = +(v[1] || 0), b = v[2] === '1', d = v[3] === '1';
	var h = '<div class="box"><h3>Safe Search</h3><div class="muted mb3">Forces filtered search results on every device in your home, even if someone turns the setting off in their browser. Stays on while blocking is paused.</div>';
	h += '<div class="src"><label class="sw"><input type="checkbox" id="ss-g"' + (g ? ' checked' : '') + '/><span></span></label><div class="bd"><div class="nm">Google SafeSearch</div><div class="muted">Hides explicit images, videos and websites in Google results.</div></div></div>';
	h += '<div class="src"><div style="width:38px"></div><div class="bd"><div class="nm">YouTube Restricted Mode</div><div class="muted">Hides mature videos and comments. Strict hides more.</div>';
	h += '<select class="in mt1" id="ss-y">' + ['Off', 'Moderate', 'Strict'].map(function (o, k) { return '<option value="' + k + '"' + (y === k ? ' selected' : '') + '>' + o + '</option>'; }).join('') + '</select></div></div>';
	h += '<div class="src"><label class="sw"><input type="checkbox" id="ss-b"' + (b ? ' checked' : '') + '/><span></span></label><div class="bd"><div class="nm">Bing strict SafeSearch</div><div class="muted">Also covers Bing results inside Microsoft apps.</div></div></div>';
	h += '<div class="src"><label class="sw"><input type="checkbox" id="ss-d"' + (d ? ' checked' : '') + '/><span></span></label><div class="bd"><div class="nm">DuckDuckGo safe search</div></div></div>';
	h += '<div class="row mt3"><button class="btn g" onclick="ssSave()">Save</button></div></div>';
	h += '<div class="box muted">To check it works, search on Google: you should see "SafeSearch is on" and can\'t turn it off. On YouTube, Restricted Mode shows as locked. For it to hold, also turn on <b>Encrypted DNS (DoH) servers</b> in Block lists, so browsers can\'t use their own DNS.</div>';
	return h;
}
function ssSave() {
	var v = (el('ss-g').checked ? '1' : '0') + ',' + el('ss-y').value + ',' + (el('ss-b').checked ? '1' : '0') + ',' + (el('ss-d').checked ? '1' : '0');
	run('ss', '-', v, 'Saving Safe Search…').then(function (st) { if (st && st.req.ok) { touchedClear('ss-'); render(); } });
}

/* ===== 2.5: health check ===== */
function runHealth() {
	return run('health', '-', '-', 'Running health check (about 10 seconds)…').then(function (st) {
		if (!st) return;
		return getFile('health.htm').then(function (t) { DV.health = t.split('\n').filter(Boolean).map(function (l) { return l.split('|'); }); render(); });
	});
}
/* ===== 2.8: counters, logging, swap, devices ===== */
function pct(a, b) { return b > 0 ? Math.round(a * 100 / b) + '% of ' + fmt(b) + ' lookups' : 'no lookups yet'; }
function countCards(s) {
	var c = s.counts || {}, h = '<div class="cards kpi">';
	var off = s.log_state === 'off';
	h += card('Blocked today', off && !c.day ? '—' : fmt(c.day || 0), 'acc', 'teal') .replace('</div></div>', '</div><div class="muted sm">' + (off ? 'counting is off' : pct(c.day || 0, c.dayq || 0)) + '</div></div>');
	h += card('Blocked this month', off && !c.month ? '—' : fmt(c.month || 0), 'amb', 'amber').replace('</div></div>', '</div><div class="muted sm">' + (off ? 'counting is off' : pct(c.month || 0, c.monthq || 0)) + '</div></div>');
	var y = (c.yday || '').split(' ');
	if (y[0]) h += card('Yesterday', fmt(+y[1] || 0), 'blu', 'blue').replace('</div></div>', '</div><div class="muted sm">' + pct(+y[1] || 0, +y[2] || 0) + '</div></div>');
	h += '</div>';
	if (off) h += '<div class="muted" style="margin:-4px 0 8px">Counters are off. Turn on "Count blocked lookups" in the Health tab.</div>';
	else h += '<div class="muted" style="margin:-4px 0 8px">Counted every 5 minutes. A lookup is one request from a device; a blocked site can mean several.</div>';
	return h;
}
function logBar(s) {
	var h = '<div class="box">';
	if (s.log_on) {
		var m = Math.ceil((+s.log_left || 0) / 60);
		h += '<div class="row jb"><span><b>Full query log is on</b> <span class="muted">' + (s.log_mode === 'always' ? 'always' : m + ' minute' + (m === 1 ? '' : 's') + ' left') + '</span></span>';
		if (s.log_mode !== 'always') h += '<button class="btn s" onclick="run(\'logmode\',\'-\',\'' + (s.log_mode === 'off' ? 'off' : 'count') + '\',\'Turning the full log off…\')">Turn off now</button>';
	} else {
		h += '<div class="row jb"><span><b>The full query log is off</b> <span class="muted">to save CPU and the USB drive. Blocked counts still work.</span></span>';
		h += '<button class="btn g" onclick="run(\'logmode\',\'-\',\'hour\',\'Turning on the full log for an hour (DNS restarts)…\').then(function(){loadLog()})">Log for 1 hour</button>';
	}
	return h + '</div></div>';
}
function logBox() {
	var st = DV.st || {}, mode = st.log_mode || 'count';
	var h = '<div class="box"><b>Query logging</b><div class="muted">Counting keeps a small log in memory, adds it up every 5 minutes and throws it away. The full log writes every lookup to the USB drive (needed for the Live log and Activity tabs). Now: ' + esc(st.log_state === 'full' ? 'full log' : (st.log_state === 'count' ? 'counting only' : 'off')) + ', log file ' + esc(st.log_mb || 0) + ' MB.</div>';
	h += '<div class="row mt2"><select id="log-mode">';
	[['count', 'Count blocked lookups only (recommended)'], ['always', 'Full log, always on'], ['off', 'Off (no counters)']].forEach(function (o) { h += '<option value="' + o[0] + '"' + (o[0] === mode ? ' selected' : '') + '>' + o[1] + '</option>'; });
	h += '</select><button class="btn g" onclick="run(\'logmode\',\'-\',el(\'log-mode\').value,\'Saving (DNS restarts)…\')">Save</button>';
	if (!st.log_on) h += '<button class="btn" onclick="run(\'logmode\',\'-\',\'hour\',\'Turning on the full log for an hour…\')">Full log for 1 hour</button>';
	return h + '</div></div>';
}
function swapBox() {
	var st = DV.st || {};
	if (+st.swap_mb > 0 && !st.swap_job) return '';
	var h = '<div class="box"><b>Swap file</b><div class="muted">' + (st.swap_job ? 'Creating a 1 GB swap file on the USB drive… this takes 2 to 5 minutes. Refresh to check.' : 'No swap is set up. A 1 GB swap file on the USB drive stops big block-list updates from running out of memory. Needs 1.5 GB free.') + '</div>';
	if (!st.swap_job) h += '<div class="row mt2"><button class="btn g" onclick="ask(\'Create a 1 GB swap file on the USB drive?\',{ok:\'Create swap file\'}).then(function(o){if(o)run(\'swap\',\'-\',\'-\',\'Starting…\')})">Create swap file</button></div>';
	return h + '</div>';
}
var SCATS = ['Adult content', 'Dating', 'Gambling', 'VPN & proxy', 'Social media', 'Gaming', 'Video & streaming', 'Messaging & calls', 'Music & audio', 'Shopping', 'File sharing'];
var PROFS = [['', 'Normal'], ['strict', 'Strict (kids)'], ['open', 'No ad blocking']];
function profName(p) { return p === 'strict' ? 'Strict' : (p === 'open' ? 'No ad blocking' : 'Normal'); }
function devSelInit(s) {
	if (DV.devSel && DV.devSel.dirty) return;   // never throw away unsaved changes
	var p = {}, who = {}, people = {};
	(DV.people || []).forEach(function (x) { people[x.id] = { name: x.name, prof: x.prof }; });
	(DV.devs || []).forEach(function (d) { if (d.prof) p[d.mac] = d.prof; if (d.person && people[d.person]) who[d.mac] = d.person; });
	var sp = (s.strict || '|').split('|'), cats = {};
	if (sp[0] === '' && sp[1] === '') [0, 1, 2, 3].forEach(function (i) { cats[i] = 1; });
	else sp[0].split('.').forEach(function (i) { if (i !== '') cats[+i] = 1; });
	var bed = {};
	Object.keys(people).forEach(function (id) {
		var b = (DV.bed || {})[id];
		bed[id] = b ? { on: b.on, st: b.st, en: b.en, days: Object.assign({}, b.days) } : { on: false, st: '21:00', en: '06:30', days: { 0: 1, 1: 1, 2: 1, 3: 1, 4: 1 } };
	});
	var focus = {}, fcats = {};
	Object.keys(people).forEach(function (id) {
		var f = (DV.focus || {})[id];
		focus[id] = f ? { on: f.on, st: f.st, en: f.en, days: Object.assign({}, f.days) } : { on: false, st: '16:00', en: '19:00', days: { 0: 1, 1: 1, 2: 1, 3: 1, 4: 1 } };
	});
	(DV.focusCats === null || DV.focusCats === undefined ? '4.5.6' : DV.focusCats).split('.').forEach(function (i) { if (i !== '') fcats[+i] = 1; });
	DV.devSel = { p: p, who: who, people: people, bed: bed, focus: focus, fcats: fcats, cats: cats, ss: sp[1] === '' ? true : sp[1] === '1', fd: s.fdns || '00', dirty: false };
}
// a device in a person's group follows the person's rule
function effProf(mac) { var S = DV.devSel, w = S.who[mac]; return w && S.people[w] ? S.people[w].prof : (S.p[mac] || ''); }
function devDirty() { DV.devSel.dirty = true; var d = el('dev-dirty'); if (d) d.textContent = 'Unsaved changes'; }
function devRow(d, compact) {
	var S = DV.devSel, w = S.who[d.mac] || '', ep = effProf(d.mac), mac = esc(d.mac);
	var h = '<tr><td>' + (d.name ? esc(d.name) : '<span class="muted">' + esc(devGuess(d) || 'Unknown') + '</span>') + ' <button type="button" class="btn s lnk" data-keep onclick="devRename(\'' + mac + '\')" aria-label="Rename ' + esc(devGuess(d) || d.mac) + '">Rename</button>' + (compact ? '' : '<div class="muted sm">' + esc(d.maker || '') + '</div>') + '</td>';
	h += '<td class="mono sm">' + (d.ip === '-' ? '<span class="muted">offline</span>' : esc(d.ip)) + '<br><span class="muted">' + mac + '</span></td>';
	// person
	h += '<td><label class="muted sm db">Person</label><select class="dev-sel" aria-label="Person for ' + esc(devGuess(d) || d.mac) + '" onchange="devSetWho(\'' + mac + '\',this.value)"><option value="">— none —</option>';
	Object.keys(S.people).forEach(function (id) { h += '<option value="' + id + '"' + (id === w ? ' selected' : '') + '>' + esc(S.people[id].name) + '</option>'; });
	h += '<option value="+">+ New person…</option></select></td>';
	// rule
	h += '<td><label class="muted sm db">Rule</label>';
	if (w) h += '<span class="pill ' + (ep || 'normal') + '" title="Set by ' + esc(S.people[w].name) + '\'s profile">' + profName(ep) + '</span> <span class="muted sm">from ' + esc(S.people[w].name) + '</span>';
	else {
		h += '<select class="dev-sel" aria-label="Rule for ' + esc(devGuess(d) || d.mac) + '" onchange="DV.devSel.p[\'' + mac + '\']=this.value;devDirty();render()">';
		PROFS.forEach(function (o) { h += '<option value="' + o[0] + '"' + (o[0] === ep ? ' selected' : '') + '>' + o[1] + '</option>'; });
		h += '</select>';
	}
	h += '</td><td>' + dpCell(d, DV.st || {}) + '</td>';
	return h + '</tr>';
}
function dpCell(d, s) {
	var m = bedMap(s.dpause), mac = esc(d.mac);
	if (m[d.mac]) {
		var t = new Date(+m[d.mac] * 1000), tt = ('0' + t.getHours()).slice(-2) + ':' + ('0' + t.getMinutes()).slice(-2);
		return '<label class="muted sm db">Blocking</label><span class="pill open">Paused until ' + tt + '</span> <button type="button" class="btn s" onclick="run(\'dpause\',\'-\',\'' + mac + ':0\',\'Turning blocking back on…\')">Resume</button>';
	}
	return '<label class="muted" style="font-size:12px;display:block" for="dp-' + mac + '">Pause blocking</label><span class="row" style="gap:4px"><select id="dp-' + mac + '" aria-label="Pause length">' + PAUSE_QUICK.concat(PAUSE_MORE).map(function (o) { return '<option value="' + o[0] + '"' + (o[0] === 30 ? ' selected' : '') + '>' + o[1] + '</option>'; }).join('') + '<option value="morning">Until 7:00 AM</option></select><button type="button" class="btn s" onclick="var v=el(\'dp-' + mac + '\').value;run(\'dpause\',\'-\',\'' + mac + ':\'+(v===\'morning\'?minsToMorning():v),\'Pausing blocking on this device…\')">Pause</button></span>';
}
function devRename(mac) {
	var d = (DV.devs || []).filter(function (x) { return x.mac === mac; })[0]; if (!d) return;
	askName('Name for this device (leave empty to use the router\'s name again):', d.own ? d.name : (d.name || '')).then(function (nm) {
		if (nm === null || nm === undefined) return;
		nm = String(nm).replace(/[|,;=]/g, ' ').trim().slice(0, 24);
		if (d.own && nm === d.name) return;
		var enc = encodeURIComponent(nm).replace(/[!'()*]/g, function (ch) { return '%' + ch.charCodeAt(0).toString(16).toUpperCase(); });
		run('dname', '-', mac + '=' + enc, nm ? 'Renaming device…' : 'Removing the name…');
	});
}
function devSetWho(mac, v) {
	if (v === '+') {
		personAdd(function (id) { if (id) DV.devSel.who[mac] = id; devDirty(); render(); });
		return;
	}
	if (v) DV.devSel.who[mac] = v; else delete DV.devSel.who[mac];
	devDirty(); render();
}
// asks for a name, then calls done(id) with the new person's id ('' when cancelled)
function personAdd(done) {
	askName('Name for this person (for example a child\'s name):', '').then(function (nm) {
		if (!DV.devSel) return;
		var id = personNew(nm);
		if (done) done(id); else if (id) render();
	});
}
function personNew(nm) {
	nm = (nm || '').replace(/[|,;=]/g, ' ').trim().slice(0, 24);
	if (!nm) return '';
	var S = DV.devSel, id = 1;
	Object.keys(S.people).forEach(function (k) { if (+k >= id) id = +k + 1; });
	S.people[String(id)] = { name: nm, prof: 'strict' };
	S.bed[String(id)] = { on: false, st: '21:00', en: '06:30', days: { 0: 1, 1: 1, 2: 1, 3: 1, 4: 1 } };
	S.focus[String(id)] = { on: false, st: '16:00', en: '19:00', days: { 0: 1, 1: 1, 2: 1, 3: 1, 4: 1 } };
	devDirty();
	return String(id);
}
function personSet(id, prof) { DV.devSel.people[id].prof = prof; devDirty(); render(); }
function personRename(id) {
	var S = DV.devSel;
	askName('New name:', S.people[id].name).then(function (nm) {
		nm = (nm || '').replace(/[|,;=]/g, ' ').trim().slice(0, 24);
		if (nm) { S.people[id].name = nm; devDirty(); render(); }
	});
}
function personDel(id) {
	var S = DV.devSel;
	ask('Remove ' + S.people[id].name + '? Their devices go back to Normal.', { ok: 'Remove', danger: 1 }).then(function (o) {
		if (!o) return;
		Object.keys(S.who).forEach(function (m) { if (S.who[m] === id) { delete S.who[m]; delete S.p[m]; } });
		delete S.people[id]; delete S.bed[id]; delete S.focus[id]; devDirty(); render();
	});
}
function devSortName(a, b) { return (devGuess(a) || a.ip).toLowerCase().localeCompare((devGuess(b) || b.ip).toLowerCase()); }
function viewDevices(s) {
	devSelInit(s);
	var S = DV.devSel, h = '', all = (DV.devs || []).slice().sort(devSortName);
	// save bar
	h += '<div class="box" style="position:sticky;top:0;z-index:2"><div class="row jb"><span><b>Devices &amp; people</b> <span id="dev-dirty" class="dirty">' + (S.dirty ? 'Unsaved changes' : '') + '</span></span><span class="row"><button class="btn" onclick="personAdd()">+ Add person</button><button class="btn g" onclick="devSave()">Save devices</button></span></div></div>';
	// people with their devices
	var ids = Object.keys(S.people);
	h += '<div class="box"><h3>People</h3><div class="muted">Give each child a profile, then assign all of their devices to it. Changing the person\'s rule changes every device they own. Bedtime turns the internet off on all their devices at set times; the router checks every 5 minutes.</div>';
	if (!ids.length) h += '<div class="muted mt2">No people yet. Press <b>+ Add person</b>, or pick “+ New person…” next to a device below.</div>';
	ids.forEach(function (id) {
		var P = S.people[id], mine = all.filter(function (d) { return S.who[d.mac] === id; });
		h += '<div class="pcard ' + (P.prof || 'normal') + '"><div class="row jb fw g8"><span><b style="font-size:14px">' + esc(P.name) + '</b> <span class="muted">' + mine.length + ' device' + (mine.length === 1 ? '' : 's') + '</span></span>';
		h += '<span class="row"><label class="muted" for="pp-' + id + '">Rule</label><select id="pp-' + id + '" class="dev-sel" onchange="personSet(\'' + id + '\',this.value)">';
		PROFS.forEach(function (o) { h += '<option value="' + o[0] + '"' + (o[0] === P.prof ? ' selected' : '') + '>' + o[1] + '</option>'; });
		h += '</select><button class="btn s" onclick="personRename(\'' + id + '\')">Rename</button><button class="btn s" onclick="personDel(\'' + id + '\')">Remove</button></span></div>';
		h += bedBlock(id, s) + focusBlock(id, s);
		if (mine.length) {
			h += '<div class="tw"><table class="t mt1">';
			mine.forEach(function (d) { h += devRow(d, true); });
			h += '</table></div>';
		} else h += '<div class="muted mt1">No devices yet. Choose ' + esc(P.name) + ' in the Person column below.</div>';
		h += '</div>';
	});
	h += '</div>';
	// devices with their own rule, not in a person
	var solo = all.filter(function (d) { return !S.who[d.mac] && S.p[d.mac]; });
	h += '<div class="box"><h3>Devices with their own rule (' + solo.length + ')</h3>';
	if (solo.length) { h += '<div class="tw"><table class="t">'; solo.forEach(function (d) { h += devRow(d, false); }); h += '</table></div>'; }
	else h += '<div class="muted">None. Devices you set to Strict or No ad blocking without a person show up here.</div>';
	h += '</div>';
	// all devices
	h += '<div class="box"><h3>All devices (' + all.length + ')</h3>';
	h += '<div class="muted my1">Names come from the router\'s client list, then the network map, then the device itself. Rename devices in the router\'s Network Map to make them easier to spot.</div>';
	var q = (DV.devQ || '').toLowerCase().trim(), hit = function (d) { return !q || [devGuess(d), d.ip, d.mac, d.maker].join(' ').toLowerCase().indexOf(q) >= 0; };
	var onl = all.filter(function (d) { return d.ip !== '-' && hit(d); }), offl = all.filter(function (d) { return d.ip === '-' && hit(d); });
	h += '<input class="in mt1" id="dev-q" type="search" placeholder="Find a device by name, IP or maker" aria-label="Find a device" value="' + esc(DV.devQ || '') + '" oninput="DV.devQ=this.value;render()" style="width:100%;max-width:420px"/>';
	h += '<div class="tw mt2"><table class="t">';
	onl.forEach(function (d) { h += devRow(d, false); });
	if (!onl.length) h += '<tr><td class="muted">' + (q ? 'No online device matches.' : 'No devices online.') + '</td></tr>';
	h += '</table></div>';
	if (offl.length) {
		h += '<details class="mt2"' + (q || DV.devOffOpen ? ' open' : '') + ' ontoggle="DV.devOffOpen=this.open"><summary>Offline devices (' + offl.length + ')</summary><div class="tw"><table class="t">';
		offl.forEach(function (d) { h += devRow(d, false); });
		h += '</table></div></details>';
	}
	h += '<div class="muted mt1">Rules match each device\'s Wi-Fi address (MAC). Phones with a "private" address keep it per network, so it stays the same at home.</div></div>';
	// strict profile settings
	h += '<div class="box"><h3>What Strict blocks</h3><div class="muted">Applies to every Strict person and device. Normal ad blocking still applies.' + (s.prof && s.prof.indexOf('s') >= 0 ? ' <span class="ok">Running.</span>' : '') + '</div><div class="svgrid mt2">';
	SCATS.forEach(function (c, i) { h += '<label class="row g6"><input type="checkbox"' + (S.cats[i] ? ' checked' : '') + ' onchange="DV.devSel.cats[' + i + ']=this.checked?1:0;devDirty()"/>' + esc(c) + '</label>'; });
	h += '</div><label class="row mt1"><input type="checkbox"' + (S.ss ? ' checked' : '') + ' onchange="DV.devSel.ss=this.checked;devDirty()"/> Force Safe Search</label></div>';
	h += '<div class="box"><h3>What Focus time blocks</h3><div class="muted">During a person\'s focus time (homework time, for example) these are blocked on all their devices, together with everything Strict blocks and Safe Search. School and search sites keep working.' + (s.prof && s.prof.indexOf('f') >= 0 ? ' <span class="ok">Focus time is on now.</span>' : '') + '</div><div class="svgrid mt2">';
	SCATS.forEach(function (c, i) { h += '<label class="row g6"><input type="checkbox"' + (S.fcats[i] ? ' checked' : '') + ' onchange="DV.devSel.fcats[' + i + ']=this.checked?1:0;devDirty()"/>' + esc(c) + '</label>'; });
	h += '</div></div>';
	// bypass protection
	h += '<div class="box"><h3>Stop devices from skipping the ad blocker</h3>';
	h += '<label class="row"><input type="checkbox" id="fd-dns"' + (S.fd.charAt(0) === '1' ? ' checked' : '') + '/> Every device uses the router\'s DNS <span class="muted">(catches devices set to 8.8.8.8 and similar)</span></label>';
	h += '<label class="row"><input type="checkbox" id="fd-dot"' + (S.fd.charAt(1) === '1' ? ' checked' : '') + '/> Block encrypted DNS on port 853 <span class="muted">(Android "Private DNS" and similar)</span></label>';
	h += '<div class="muted">Status: ' + (s.fdns_on ? '<span class="ok">DNS redirect active</span>' : 'DNS redirect off') + '. For browsers using DNS over HTTPS, also turn on "Encrypted DNS (DoH) servers" in Block lists.</div>';
	h += '<div class="row mt2"><button class="btn g" onclick="fdSave()">Save</button></div></div>';
	return h;
}
function fdSave() {
	var v = (el('fd-dns').checked ? '1' : '0') + ',' + (el('fd-dot').checked ? '1' : '0');
	DV.devSel.fd = v.replace(',', '');
	run('fdns', '-', v, 'Saving (the router firewall restarts)…');
}
function devSave() {
	var S = DV.devSel, parts = [], c = [];
	SCATS.forEach(function (x, i) { if (S.cats[i]) c.push(i); });
	parts.push('c=' + c.join('.')); parts.push('ss=' + (S.ss ? 1 : 0));
	Object.keys(S.people).forEach(function (id) {
		var nm = encodeURIComponent(S.people[id].name).replace(/[!'()*]/g, function (ch) { return '%' + ch.charCodeAt(0).toString(16).toUpperCase(); });
		parts.push('p' + id + '=' + nm + ':' + (S.people[id].prof || 'normal'));
	});
	var macs = {};
	Object.keys(S.p).forEach(function (m) { macs[m] = 1; });
	Object.keys(S.who).forEach(function (m) { macs[m] = 1; });
	Object.keys(macs).forEach(function (m) {
		var w = S.who[m] || '', r = effProf(m) || 'normal';
		if (r === 'normal' && !w) return;
		parts.push(m + '=' + r + (w ? ':' + w : ''));
	});
	var items = parts.join(',');
	if (items.length > 1400) { showMsg('bad', 'Too many devices and people to save at once (about 40 devices is the limit).'); return; }
	var bed = [];
	Object.keys(S.people).forEach(function (id) {
		var b = S.bed[id]; if (!b) return;
		bed.push(id + '=' + Object.keys(b.days).filter(function (d) { return b.days[d]; }).sort().join('') + '.' + b.st.replace(':', '') + '.' + b.en.replace(':', '') + '.' + (b.on ? 1 : 0));
	});
	var foc = [];
	Object.keys(S.people).forEach(function (id) {
		var f = S.focus[id]; if (!f) return;
		foc.push(id + '=' + Object.keys(f.days).filter(function (d) { return f.days[d]; }).sort().join('') + '.' + f.st.replace(':', '') + '.' + f.en.replace(':', '') + '.' + (f.on ? 1 : 0));
	});
	var fc = []; SCATS.forEach(function (x, i) { if (S.fcats[i]) fc.push(i); }); foc.push('c=' + fc.join('.'));
	function need(st) { if (!st) throw new Error('The router did not take the change. Your edits are still here; press Save devices again.'); return st; }
	run('devp', '-', items, 'Saving device rules…').then(need).then(function () {
		return run('bed', '-', bed.join(',') || '-', 'Saving bedtimes…');
	}).then(need).then(function () {
		return run('focus', '-', foc.join(','), 'Saving focus times…');
	}).then(need).then(function (st) {
		DV.devSel = null; render();
		if (st.req.ok) showMsg('ok', 'Saved: ' + Object.keys(S.people).length + ' person(s), ' + (items.split(',').length - 2 - Object.keys(S.people).length) + ' device rule(s).');
	}).catch(function (e) { showMsg('bad', e.message); render(); });
}

/* ===== 4.0: focus time, weekly report, top sites, email alerts ===== */
function focusBlock(id, s) {
	var b = DV.devSel.focus[id], now = bedMap(s.focus_now), h = '<div class="bed mt2 pt2 bt">';
	var set = 'DV.devSel.focus[\'' + id + '\']';
	h += '<div class="row fw g8"><label class="row g6"><input type="checkbox"' + (b.on ? ' checked' : '') + ' onchange="' + set + '.on=this.checked;devDirty();render()"/> <b>Focus time</b></label>';
	h += '<span class="muted">distractions blocked from</span><input type="time" aria-label="Focus time starts" value="' + esc(b.st) + '" onchange="' + set + '.st=this.value||\'16:00\';devDirty()"' + (b.on ? '' : ' disabled') + '/>';
	h += '<span class="muted">to</span><input type="time" aria-label="Focus time ends" value="' + esc(b.en) + '" onchange="' + set + '.en=this.value||\'19:00\';devDirty()"' + (b.on ? '' : ' disabled') + '/></div>';
	h += '<div class="row" style="flex-wrap:wrap;gap:4px;margin-top:6px"><span class="muted" style="font-size:12px;margin-right:4px">On</span>';
	DAYS.forEach(function (d, i) {
		var on = !!b.days[i];
		h += '<button type="button" class="btn s' + (on ? ' g' : '') + '" aria-pressed="' + on + '"' + (b.on ? '' : ' disabled') + ' onclick="var B=' + set + ';B.days[' + i + ']=B.days[' + i + ']?0:1;devDirty();render()">' + d + '</button>';
	});
	h += '<button type="button" class="btn s"' + (b.on ? '' : ' disabled') + ' onclick="' + set + '.days={0:1,1:1,2:1,3:1,4:1};devDirty();render()">School days</button></div>';
	if (now[id]) h += '<div class="row mt2" role="status"><span class="pill open">Focus time now · until ' + esc(hhmm(now[id])) + '</span></div>';
	if (b.on && b.st === b.en) h += '<div class="bad mt0 sm">Start and end times are the same.</div>';
	return h + '</div>';
}
function loadReport() {
	return getFile('report.htm').then(function (t) {
		var R = { w: null, p: [], top: {} };
		t.split('\n').forEach(function (l) {
			var p = l.split('|');
			if (p[0] === 'W') R.w = { from: p[1], to: p[2], made: p[3] };
			else if (p[0] === 'P') R.p.push({ id: p[1], b: +p[2], q: +p[3], bed: +p[4], x: +p[5] });
			else if (p[0] === 'T') (R.top[p[1]] = R.top[p[1]] || []).push([p[2], +p[3]]);
		});
		DV.report = R.w ? R : null; render();
	}).catch(function () { DV.report = null; });
}
function reportBox() {
	var R = DV.report, h = '<div class="box"><div class="row jb fw g8"><h3 class="m0">Last 7 days per person</h3><button type="button" class="btn s" onclick="run(\'report\',\'-\',\'-\',\'Updating the report…\').then(loadReport)">Update report</button></div>';
	if (!R) return h + '<div class="muted mt1">No report yet. It builds every morning; press Update report to make one now.</div></div>';
	var names = {}; (DV.people || []).forEach(function (p) { names[p.id] = p.name; });
	h += '<div class="muted" style="font-size:12px;margin:4px 0 8px">' + esc(R.w.from) + ' to ' + esc(R.w.to) + ' · made ' + esc(R.w.made) + '</div><div class="cards">';
	R.p.filter(function (p) { return p.id === '-' ? p.q > 0 : true; }).forEach(function (p) {
		var nm = p.id === '-' ? 'Other devices' : (names[p.id] || 'Person ' + p.id), top = (R.top[p.id] || []).slice(0, 3);
		var sub = (p.q ? Math.round(p.b * 100 / p.q) + '% of ' + fmt(p.q) + ' lookups' : 'no lookups counted');
		if (p.bed) sub += ' · bedtime ' + Math.floor(p.bed / 60) + 'h ' + (p.bed % 60) + 'm';
		if (p.x) sub += ' · extra time ' + p.x + ' min';
		h += '<div class="card t-' + ['teal', 'amber', 'blue', 'rose', 'green'][R.p.indexOf(p) % 5] + '"><div class="k">' + esc(nm) + '</div><div class="v acc">' + fmt(p.b) + ' <span class="muted sm">blocked</span></div><div class="muted sm">' + sub + '</div>';
		if (top.length) h += '<div class="muted sm mt0">Top: ' + top.map(function (x) { return esc(x[0]); }).join(', ') + '</div>';
		h += '</div>';
	});
	return h + '</div></div>';
}
function topSitesBox() {
	var devs = (DV.devs || []).slice().sort(devSortName), sel = DV.topDev || (devs[0] && devs[0].mac) || '';
	var h = '<div class="box"><h3>Top sites per device</h3><div class="muted sm">What one device looks up most, and what was blocked. Works with counting only, no full log needed. Lookups from Strict, Focus and paused devices are included.</div>';
	h += '<div class="row mt2 g8 fw"><label class="muted" for="ts-dev">Device</label><select id="ts-dev">';
	devs.forEach(function (d) { h += '<option value="' + esc(d.mac) + '"' + (d.mac === sel ? ' selected' : '') + '>' + esc(devGuess(d) || d.ip) + (d.ip !== '-' ? ' (' + esc(d.ip) + ')' : '') + '</option>'; });
	h += '</select><select id="ts-days" aria-label="Period"><option value="1"' + (DV.topDays === 7 ? '' : ' selected') + '>Today</option><option value="7"' + (DV.topDays === 7 ? ' selected' : '') + '>Last 7 days</option></select>';
	h += '<button type="button" class="btn g" onclick="topLoad()">Show</button></div>';
	var T = DV.top;
	if (T && T.mac === sel) {
		h += '<div class="row" style="gap:16px;align-items:flex-start;flex-wrap:wrap;margin-top:10px"><div style="flex:1;min-width:280px"><b>Most looked up</b><div class="tw"><table class="t">';
		if (!T.q.length) h += '<tr><td class="muted">Nothing counted yet.</td></tr>';
		T.q.forEach(function (r) { h += '<tr><td class="mono sm">' + esc(r[0]) + '</td><td>' + fmt(r[1]) + '</td><td><button type="button" class="btn s" onclick="topBlock(\'' + jq(r[0]) + '\')">Block</button></td></tr>'; });
		h += '</table></div></div><div style="flex:1;min-width:280px"><b>Most blocked</b><div class="tw"><table class="t">';
		if (!T.b.length) h += '<tr><td class="muted">Nothing blocked yet.</td></tr>';
		T.b.forEach(function (r) { h += '<tr><td class="mono sm">' + esc(r[0]) + (r[3] ? '<div class="muted" style="font-family:inherit">part of ' + esc(r[3]) + '</div>' : '') + '</td><td>' + fmt(r[1]) + '</td><td>' + (r[2] ? '<button type="button" class="btn s" onclick="ask(\'Block all of ' + esc(r[3]) + ' for every device?\',{ok:\'Block\'}).then(function(o){if(o)run(\'svc_on\',\'-\',\'' + jq(r[2]) + '\',\'Blocking ' + esc(r[3]) + '…\')})">Block ' + esc(r[3]) + '</button>' : '') + '</td></tr>'; });
		h += '</table></div></div></div>';
	}
	return h + '</div>';
}
function topLoad() {
	var mac = el('ts-dev').value, days = +el('ts-days').value;
	DV.topDev = mac; DV.topDays = days;
	run('devstats', '-', mac + ':' + days, 'Counting this device\'s lookups…').then(function () {
		return getFile('devstats.htm').then(function (t) {
			var q = [], b = [];
			t.split('\n').forEach(function (l) {
				var p = l.split('|');
				if (p[0] === 'Q') q.push([p[1], +p[2]]);
				else if (p[0] === 'B') b.push([p[1], +p[2], p[3] || '', p[4] || '']);
			});
			DV.top = { mac: mac, q: q, b: b }; render();
		});
	});
}
function topBlock(d) {
	ask('Add ' + d + ' to the denylist? It will be blocked for every device.', { ok: 'Block' }).then(function (o) {
		if (o) editList('add', 'deny', [d]).then(function () { topLoad(); });
	});
}
function notifyBox() {
	var st = DV.st || {}, on = String(st.notify || '').charAt(0) === '1', boot = String(st.notify || '').charAt(1) === '1';
	var h = '<div class="box"><b>Email alerts</b><div class="muted">Sends an email when something needs attention: a device profile stops, a list update fails, DNS had to be undone, or the router restarted. Uses the email you set up in amtm (option em). Also sends the weekly report on Sunday morning.</div>';
	if (!st.mail_ready) h += '<div class="bad sm mt1">Email is not set up in amtm yet. In SSH run <span class="mono">amtm</span>, choose <b>em</b>, then come back and press Send test email.</div>';
	h += '<div class="row" style="margin-top:8px;gap:12px;flex-wrap:wrap"><label class="row g6"><input type="checkbox" id="nt-on"' + (on ? ' checked' : '') + '/> Email me alerts</label><label class="row g6"><input type="checkbox" id="nt-boot"' + (boot ? ' checked' : '') + '/> Also when the router restarts</label>';
	h += '<button type="button" class="btn g" onclick="run(\'notify\',\'-\',(el(\'nt-on\').checked?1:0)+\',\'+(el(\'nt-boot\').checked?1:0),\'Saving…\')">Save</button><button type="button" class="btn" onclick="run(\'notify\',\'-\',\'test\',\'Sending a test email…\')">Send test email</button></div>';
	return h + '</div>';
}

/* ===== 3.0: bedtime ===== */
var DAYS = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'];
function bedMap(str) { var m = {}; String(str || '').split(' ').forEach(function (x) { var p = x.split('@'); if (p[0]) m[p[0]] = p[1]; }); return m; }
function hhmm(t) { t = String(t || ''); return t.length === 4 ? t.slice(0, 2) + ':' + t.slice(2) : t; }
function bedBlock(id, s) {
	var b = DV.devSel.bed[id], now = bedMap(s.bed_now), ex = bedMap(s.bed_x), h = '<div class="bed mt2 pt2 bt">';
	h += '<div class="row fw g8"><label class="row g6"><input type="checkbox"' + (b.on ? ' checked' : '') + ' onchange="DV.devSel.bed[\'' + id + '\'].on=this.checked;devDirty();render()"/> <b>Bedtime</b></label>';
	h += '<span class="muted">internet off from</span><input type="time" aria-label="Bedtime starts" value="' + esc(b.st) + '" onchange="DV.devSel.bed[\'' + id + '\'].st=this.value||\'21:00\';devDirty()"' + (b.on ? '' : ' disabled') + '/>';
	h += '<span class="muted">to</span><input type="time" aria-label="Bedtime ends" value="' + esc(b.en) + '" onchange="DV.devSel.bed[\'' + id + '\'].en=this.value||\'06:30\';devDirty()"' + (b.on ? '' : ' disabled') + '/></div>';
	h += '<div class="row" style="flex-wrap:wrap;gap:4px;margin-top:6px"><span class="muted" style="font-size:12px;margin-right:4px">Nights starting on</span>';
	DAYS.forEach(function (d, i) {
		var on = !!b.days[i];
		h += '<button type="button" class="btn s' + (on ? ' g' : '') + '" aria-pressed="' + on + '"' + (b.on ? '' : ' disabled') + ' onclick="var B=DV.devSel.bed[\'' + id + '\'];B.days[' + i + ']=B.days[' + i + ']?0:1;devDirty();render()">' + d + '</button>';
	});
	h += '<button type="button" class="btn s"' + (b.on ? '' : ' disabled') + ' onclick="DV.devSel.bed[\'' + id + '\'].days={0:1,1:1,2:1,3:1,4:1};devDirty();render()">School nights</button>';
	h += '<button type="button" class="btn s"' + (b.on ? '' : ' disabled') + ' onclick="DV.devSel.bed[\'' + id + '\'].days={0:1,1:1,2:1,3:1,4:1,5:1,6:1};devDirty();render()">Every night</button></div>';
	if (now[id]) {
		h += '<div class="row mt2 g8 fw" role="status"><span class="pill strict">Bedtime now · internet off until ' + esc(hhmm(now[id])) + '</span>';
		h += '<button class="btn s" onclick="run(\'bedx\',\'-\',\'' + id + ':30\',\'Giving 30 more minutes…\')">+30 min</button><button class="btn s" onclick="run(\'bedx\',\'-\',\'' + id + ':60\',\'Giving 1 more hour…\')">+1 hour</button></div>';
	} else if (ex[id]) {
		var t = new Date(+ex[id] * 1000), tt = ('0' + t.getHours()).slice(-2) + ':' + ('0' + t.getMinutes()).slice(-2);
		h += '<div class="row mt2 g8" role="status"><span class="pill open">Extra time until ' + tt + '</span><button class="btn s" onclick="run(\'bedx\',\'-\',\'' + id + ':0\',\'Ending extra time…\')">End extra time now</button></div>';
	}
	if (b.on && b.st === b.en) h += '<div class="bad mt0 sm">Start and end times are the same.</div>';
	return h + '</div>';
}

/* ===== 3.2: Diversion tab ===== */
function dvNum(x) { var n = parseInt(String(x || '').replace(/[^0-9]/g, ''), 10); return isNaN(n) ? '—' : fmt(n); }
function dvAct(w, v, busy, after) {
	var p = run('dvact', '-', w + ':' + v, busy);
	// Diversion applies changes in the background; read its settings again shortly after
	p.then(function () { setTimeout(function () { run('refresh', '-', '-', null); }, after || 8000); });
	return p;
}
function dvSwitch(label, help, on, w, onV, offV) {
	return '<div class="row jb py2 bt fw g8"><span><b>' + label + '</b> <span class="muted sm">' + help + '</span></span>' +
		'<span class="row g8"><span class="pill ' + (on ? 'open' : 'normal') + '">' + (on ? 'On' : 'Off') + '</span>' +
		'<button type="button" class="btn' + (on ? '' : ' g') + '" onclick="ask(\'' + (on ? 'Turn off ' : 'Turn on ') + label.toLowerCase() + '? DNS restarts.\').then(function(o){if(o)dvAct(\'' + w + '\',\'' + (on ? offV : onV) + '\',\'Applying in Diversion…\')})">' + (on ? 'Turn off' : 'Turn on') + '</button></span></div>';
}
var DV_DAYS = ['Daily', 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday', 'Monday, Thursday', 'Tuesday, Friday', 'Wednesday, Saturday', 'Thursday, Sunday', 'Friday, Monday', 'Saturday, Tuesday', 'Sunday, Wednesday'];
function viewDiversion(s) {
	var d = s.div || {}, v = s.dv || {}, h = '';
	if (!d.installed) return '<div class="box"><h3>Diversion</h3>Diversion is not installed. Install it from amtm.</div>' + divBox(s);
	var en = v.st === 'enabled';
	// header
	h += '<div class="box"><div class="row jb fw g8"><h3 class="m0">Diversion ' + esc(d.version || '') + '</h3><span class="pill ' + (en ? 'open' : 'strict') + '">' + (en ? 'Enabled' : 'Disabled') + '</span></div>';
	h += '<div class="cards mt2">';
	h += card('Blocked domains', dvNum(v.bld), 'acc');
	h += card('Ads blocked · total', dvNum(v.ads), 'ok');
	h += card('This week', dvNum(v.adsw), 'ok');
	h += card('New', dvNum(v.adsn), 'ok');
	h += '</div><div class="row jb fw g8"><span class="muted sm">Counted since ' + esc(v.since || '—') + (v.last ? ' · last count ' + esc(v.last) : '') + '</span>';
	h += '<button type="button" class="btn" onclick="dvAct(\'countads\',\'1\',\'Asking Diversion to count…\',12000)">Count ads now</button></div></div>';
	// switches
	h += '<div class="box"><h3>Settings</h3>';
	if (!v.web) h += '<div class="muted">Diversion\'s web page is not installed, so these switches are read-only. Change them in amtm.</div>';
	h += dvSwitch('Diversion', 'the whole ad blocker', en, 'state', 'enabled', 'disabled');
	h += dvSwitch('Ad-blocking', 'Dnsmasq NXDOMAIN', v.ab === 'on', 'adblocking', 'on', 'off');
	h += dvSwitch('Logging', 'Diversion\'s dnsmasq.log. DivUI\'s counters work either way', v.lg === 'on', 'logging', 'on', 'off');
	h += '<div class="row jb py2 bt fw g8"><span><b>Restart Diversion</b> <span class="muted sm">reloads its lists and DNS</span></span><button type="button" class="btn" onclick="ask(\'Restart Diversion? DNS restarts.\',{ok:\'Restart\'}).then(function(o){if(o)dvAct(\'restart\',\'1\',\'Restarting Diversion…\')})">Restart</button></div></div>';
	// blocking list
	var opts = String(v.bfopts || v.bf || '').split(',').filter(function (x) { return x; });
	h += '<div class="box"><h3>Blocking list</h3><div class="muted sm">' + dvNum(v.bfd) + ' domains in the ' + esc(v.bf || '—') + ' list · last update ' + esc(v.bflast || '—') + (v.blupd ? ' · <b>updating: ' + esc(v.blupd) + '</b>' : '') + '</div>';
	if (v.bferr) h += '<div class="bad sm mt0">Last update error: ' + esc(v.bferr) + '</div>';
	h += '<div class="row mt2 g8 fw"><label class="muted" for="dv-bf">Size</label><select id="dv-bf">';
	opts.forEach(function (o) { h += '<option value="' + esc(o) + '"' + (o === v.bf ? ' selected' : '') + (o === 'Custom' ? ' disabled' : '') + '>' + esc(o) + (o === 'Custom' ? ' (set up on Diversion\'s page)' : '') + '</option>'; });
	h += '</select><button type="button" class="btn g" onclick="var x=el(\'dv-bf\').value;if(x===DV.st.dv.bf){showMsg(\'ok\',\'That list is already in use.\');return;}ask(\'Switch Diversion to the \'+x+\' list? It downloads the new list now.\').then(function(o){if(o)dvAct(\'bftype\',x,\'Switching list…\',20000)})">Use this list</button>';
	h += '<button type="button" class="btn" onclick="dvAct(\'blupdate\',\'1\',\'Starting the list update…\',20000)">Update now</button></div>';
	h += '<div class="row mt2 g8 fw"><label class="muted" for="dv-day">Updates on</label><select id="dv-day">';
	DV_DAYS.forEach(function (o) { h += '<option' + (o === v.bfday ? ' selected' : '') + '>' + o + '</option>'; });
	h += '</select><label class="muted" for="dv-hr">at</label><select id="dv-hr">';
	for (var i = 0; i < 24; i++) h += '<option value="' + i + '"' + (String(i) === String(v.bfhour) ? ' selected' : '') + '>' + ('0' + i).slice(-2) + ':10</option>';
	h += '</select><button type="button" class="btn" onclick="var a=el(\'dv-day\').value,b=el(\'dv-hr\').value;var p=Promise.resolve();if(a!==DV.st.dv.bfday)p=p.then(function(){return run(\'dvact\',\'-\',\'bfday:\'+a,\'Saving the update day…\')});if(b!==String(DV.st.dv.bfhour))p=p.then(function(){return run(\'dvact\',\'-\',\'bfhour:\'+b,\'Saving the update hour…\')});p.then(function(){setTimeout(function(){run(\'refresh\',\'-\',\'-\',null)},8000)})">Save schedule</button></div></div>';
	// lists, communication, log
	h += '<div class="box"><h3>Lists &amp; more</h3><div class="row g8 fw"><span class="pill open">' + fmt(v.al || 0) + ' allowed</span><span class="pill strict">' + fmt(v.dn || 0) + ' denied</span>';
	h += '<button type="button" class="btn s" onclick="go(\'allow\')">Edit allowlist</button><button type="button" class="btn s" onclick="go(\'deny\')">Edit denylist</button>';
	h += '<button type="button" class="btn s" onclick="go(\'log\')">Follow DNS log</button></div>';
	h += '<div class="muted sm mt2">Communication (stats, backup and blocking-list emails) goes out on ' + esc(v.comm || '—') + '. Email setup stays in amtm (Diversion → c).</div></div>';
	return h + divBox(s);
}

/* ===== 2.9: Diversion updates ===== */
function divChk(s) { var p = String(s.divcheck || '').split('|'); return { st: p[0] || '', when: p[1] || '', ver: p[2] || '', note: p.slice(3).join('|') }; }
function divNote(s) {
	var c = divChk(s);
	if (c.st !== 'yes' || s.divup) return '';
	return '<div class="box" role="status"><div class="row jb"><span><b>Diversion update available</b> <span class="muted">you have ' + esc((s.div && s.div.version) || c.ver) + '</span></span><button class="btn g" onclick="DV.tab=\'divx\';render()">See update</button></div></div>';
}
function divBox(s) {
	var c = divChk(s), cur = (s.div && s.div.version) || c.ver || 'unknown';
	var h = '<div class="box"><h3>Update Diversion</h3><div>Installed version: <b>' + esc(cur) + '</b></div>';
	if (s.divup) {
		h += '<div class="muted my1">Updating… DNS restarts during the update, so the internet may pause for a few seconds. Do not unplug the router.</div><pre id="dv-up-log" class="mono" style="white-space:pre-wrap;max-height:260px;overflow:auto;background:#1E2B30;padding:8px;border-radius:4px">Starting…</pre>';
		if (!DV.dvPolling) { DV.dvPolling = true; setTimeout(divPoll, 2500); }
		return h + '</div>';
	}
	if (c.st === 'yes') h += '<div class="mt1"><span class="pill strict">Update available</span> <span class="muted">checked ' + esc(c.when) + '</span></div>';
	else if (c.st === 'no') h += '<div class="mt1"><span class="pill normal">Up to date</span> <span class="muted">checked ' + esc(c.when) + '</span></div>';
	else if (c.st === 'err') h += '<div class="muted mt1">' + esc(c.note) + '</div>';
	else h += '<div class="muted mt1">Not checked yet. DivUI also checks once a day by itself.</div>';
	if (c.note && c.st !== 'err') h += '<div class="muted mt0 sm">' + esc(c.note) + '</div>';
	h += '<div class="muted mt1">Uses the same update command as amtm. A DivUI backup is saved to the USB drive first, and DivUI reconnects itself to Diversion afterwards.</div>';
	h += '<div class="row mt2"><button class="btn" onclick="run(\'divcheck\',\'-\',\'-\',\'Checking for a Diversion update…\')">Check for update</button>';
	h += '<button class="btn g"' + (c.st === 'yes' ? '' : ' disabled title="Check for an update first"') + ' onclick="ask(\'Update Diversion now? DNS restarts during the update.\',{ok:\'Update Diversion\'}).then(function(o){if(o)run(\'divupdate\',\'-\',\'-\',\'Starting the Diversion update…\')})">Update Diversion</button></div>';
	if (DV.dvLog) h += '<pre class="mono" style="white-space:pre-wrap;max-height:200px;overflow:auto;background:#1E2B30;padding:8px;border-radius:4px;margin-top:8px">' + esc(DV.dvLog) + '</pre>';
	return h + '</div>';
}
function divPoll() {
	if (DV.tab !== 'divx') { DV.dvPolling = false; return; }
	Promise.all([getFile('divup.htm').catch(function () { return ''; }), getFile('divup.out.htm').catch(function () { return ''; }), getFile('status.htm').then(JSON.parse).catch(function () { return null; })]).then(function (r) {
		var log = r[0] + (r[1] ? '\n— Diversion output —\n' + r[1] : '');
		DV.dvLog = log;
		var p = el('dv-up-log'); if (p) { p.textContent = log || 'Starting…'; p.scrollTop = p.scrollHeight; }
		if (r[2]) {
			var was = DV.st && DV.st.divup;
			DV.st = r[2];
			if (!r[2].divup) { DV.dvPolling = false; if (was) showMsg('ok', 'Diversion update finished. See the log below.'); render(); return; }
		}
		setTimeout(divPoll, 3000);
	});
}

/* ===== 2.7.2: DNS cache size ===== */
function cacheBox() {
	var st = DV.st || {}, set = String(st.cache_set || '0'), now = st.cache_now || '';
	var opts = [['0', 'Firmware default' + (set === '0' && now ? ' (' + now + ')' : '')], ['1500', '1,500 entries'], ['4096', '4,096 entries (recommended)'], ['8192', '8,192 entries'], ['10000', '10,000 entries (maximum)']];
	var h = '<div class="box"><b>DNS cache</b><div class="muted">The router remembers recent lookups so repeat visits answer instantly. A bigger cache uses a little more memory (about 1 MB per 4,000 entries). If the router\'s DNS stops answering after a change, the previous size comes back by itself.</div>';
	h += '<div class="row mt2"><select id="cache-sz">';
	opts.forEach(function (o) { h += '<option value="' + o[0] + '"' + (o[0] === set ? ' selected' : '') + '>' + o[1] + '</option>'; });
	h += '</select><button class="btn g" onclick="cacheSave()">Save</button><span class="muted">In use now: ' + esc(now || 'unknown') + ' entries</span></div></div>';
	return h;
}
function cacheSave() {
	var v = el('cache-sz').value;
	run('cache', '-', v, 'Restarting DNS with the new cache size (up to 45 seconds)…').then(function () { render(); });
}

function viewHealth() {
	var h = '<div class="box"><div class="row jb"><div><b>Health check</b><div class="muted">Checks DNS, memory, the USB drive, ways devices can bypass blocking, and tests the router commands DivUI depends on.</div></div><button class="btn g" onclick="runHealth()">Run check</button></div></div>';
	h += sysNumbers(DV.st || {}) + notifyBox() + cacheBox() + logBox() + swapBox();
	if (!DV.health) return h + '<div class="muted">Running…</div>';
	var rows = DV.health.filter(function (r) { return r[0] === 'ok' || r[0] === 'warn' || r[0] === 'bad'; });
	var self = DV.health.filter(function (r) { return r[0] === 'SELF'; });
	var tm = DV.health.filter(function (r) { return r[0] === 'TIME'; })[0];
	var order = { bad: 0, warn: 1, ok: 2 };
	rows.sort(function (a, b) { return order[a[0]] - order[b[0]]; });
	h += '<div class="box">';
	rows.forEach(function (r) {
		var ic = r[0] === 'ok' ? '<span class="ok">✓</span>' : (r[0] === 'warn' ? '<span class="warn">!</span>' : '<span class="bad">✕</span>');
		h += '<div class="hc"><div class="ic">' + ic + '</div><div class="tt">' + esc(r[1]) + '</div><div>' + esc(r[2]) + '</div></div>';
	});
	h += '<div class="muted mt1">Checked ' + esc(tm ? tm[1] : '') + '</div></div>';
	var fails = self.filter(function (r) { return r[2] !== '1'; });
	h += '<div class="box"><h3>Router self-test <span class="muted fwn">' + (self.length - fails.length) + ' of ' + self.length + ' passed</span></h3>';
	if (fails.length) h += '<div class="msg bad db">These router commands behaved unexpectedly: ' + fails.map(function (r) { return esc(r[1]); }).join(', ') + '. Some DivUI features may not work. Send this list to whoever maintains your DivUI.</div>';
	h += '<div class="muted">' + self.map(function (r) { return (r[2] === '1' ? '✓ ' : '✕ ') + esc(r[1]); }).join(' · ') + '</div></div>';
	return h;
}

/* ===== 2.5: backup & restore ===== */
function doBackup() {
	run('backup', '-', '-', 'Preparing backup…').then(function (st) {
		if (!st || !st.req.ok) return;
		return getFile('backup.htm').then(function (t) {
			var a = document.createElement('a');
			a.href = URL.createObjectURL(new Blob([t], { type: 'text/plain' }));
			a.download = 'divui-backup-' + new Date().toISOString().slice(0, 10) + '.txt';
			document.body.appendChild(a); a.click(); a.remove();
			showMsg('ok', 'Backup downloaded. Keep the file somewhere safe.');
		});
	});
}
function doRestore() {
	var f = el('rs-file').files[0];
	if (!f) { showMsg('bad', 'Choose a backup file first.'); return; }
	f.text().then(function (t) {
		if (!/^#DIVUI-BACKUP 1 /.test(t) || !/\n\[end\]\s*$/.test(t)) { showMsg('bad', 'That is not a complete DivUI backup file.'); return; }
		ask('Restore this backup? Block lists, services, schedules and Safe Search will be replaced, and allowlist/denylist entries added.', { ok: 'Restore', danger: 1 }).then(function (o) {
			if (!o) return;
			uploadB64(b64FromBytes(new TextEncoder().encode(t)), 'raw', 'restore_finish', function (st) {
				if (st.req.ok) { DV.svcSel = null; DV.schEdit = null; setTimeout(watchJob, 800); }
			});
		});
	});
}


/* ===== 2.7: alerts, safe mode, router backups ===== */
function loadAlerts() {
	return getFile('alerts.htm').then(function (t) { DV.alerts = t.split('\n').filter(Boolean).map(function (l) { return l.split('|'); }).reverse(); }).catch(function () { DV.alerts = []; });
}
function alertBar(s) {
	var h = '';
	if (s.safemode) {
		h += '<div class="msg bad db"><b>Safe mode is on.</b> DNS failed with DivUI\'s rules loaded, so they are switched off to keep your internet working. Diversion\'s own blocking still works. ';
		h += '<button class="btn s" onclick="run(\'safemode_off\',\'-\',\'-\',\'Trying DivUI rules again (up to 45 seconds)…\')">Try again</button></div>';
	}
	var a = DV.alerts || [];
	if (a.length) {
		h += '<div class="box alertbox"><div class="row jb"><b>Alerts (' + a.length + ')</b>';
		h += '<button class="btn s" onclick="run(\'alerts_clear\',\'-\',\'-\',\'Clearing…\')">Dismiss all</button></div>';
		a.slice(0, 5).forEach(function (r) {
			h += '<div class="mt1 sm"><span class="' + (r[1] === 'bad' ? 'bad' : 'warn') + '">' + (r[1] === 'bad' ? '✕' : '!') + '</span> <span class="muted">' + esc(r[0]) + '</span> ' + esc(r[2]) + '</div>';
		});
		if (a.length > 5) h += '<div class="muted mt0">and ' + (a.length - 5) + ' older</div>';
		h += '</div>';
	}
	return h;
}
function loadBackups() {
	return run('backups', '-', '-', null).then(function () {
		return getFile('backups.htm').then(function (t) { DV.bk = t.split('\n').filter(Boolean).map(function (l) { return l.split('|'); }); render(); });
	}).catch(function () {});
}
function bkLabel(n) { var m = /(\d{4})(\d{2})(\d{2})-(\d{2})(\d{2})/.exec(n); return m ? m[1] + '-' + m[2] + '-' + m[3] + ' ' + m[4] + ':' + m[5] : n; }
function bkDownload(n) {
	run('backup_get', '-', n, 'Preparing download…').then(function (st) {
		if (!st || !st.req.ok) return;
		return getFile('backup.htm').then(function (t) {
			var a = document.createElement('a');
			a.href = URL.createObjectURL(new Blob([t], { type: 'text/plain' })); a.download = n;
			document.body.appendChild(a); a.click(); a.remove();
		});
	});
}
function bkRestore(n) {
	ask('Restore the backup from ' + bkLabel(n) + '? Block lists, services, schedules and Safe Search will be replaced, and allowlist/denylist entries added.', { ok: 'Restore', danger: 1 }).then(function (o) {
		if (o) run('restore_local', '-', n, 'Restoring…').then(function (st) { if (st && st.req.ok) { DV.svcSel = null; DV.schEdit = null; setTimeout(watchJob, 800); } });
	});
}
function viewRouterBackups() {
	var h = '<div class="box"><h3>Backups on the router</h3><div class="muted mb2">DivUI saves a backup to the USB drive every week and keeps the last 4.</div>';
	var b = DV.bk || [];
	if (!b.length) h += '<div class="muted">No router backups yet.</div>';
	else {
		h += '<table class="t">';
		b.forEach(function (r) {
			h += '<tr><td>' + esc(bkLabel(r[0])) + '</td><td class="n">' + fmt(Math.round((+r[1] || 0) / 1024)) + ' KB</td><td style="text-align:right;width:170px"><button class="btn s" onclick="bkDownload(\'' + jq(r[0]) + '\')">Download</button> <button class="btn s g" onclick="bkRestore(\'' + jq(r[0]) + '\')">Restore</button></td></tr>';
		});
		h += '</table>';
	}
	h += '<div class="row mt2"><button class="btn" onclick="run(\'backup_now\',\'-\',\'-\',\'Saving backup…\').then(loadBackups)">Back up now</button></div></div>';
	return h;
}

/* ----- Update DivUI from the browser ----- */
function viewUpdate(s) {
	var h = '<div class="box"><h3>Backup</h3><div class="muted mb2">One file with your allowlist, denylist, block lists, custom lists, services, schedules, Safe Search and settings. Make one before big changes or a router reset.</div>';
	h += '<button class="btn g" onclick="doBackup()">Download backup</button></div>';
	h += viewRouterBackups();
	h += '<div class="box"><h3>Restore</h3><div class="muted mb2">Choose a DivUI backup file. Allowlist and denylist entries are added to what is there; everything else is replaced.</div>';
	h += '<input type="file" id="rs-file" accept=".txt" style="color:#fff"/> <button class="btn" onclick="doRestore()">Restore backup</button></div>';
	h += '<div class="box"><h3>Update DivUI</h3><div>Installed version: <b>' + esc(s.addon) + '</b></div>';
	h += '<div class="muted mt0">Your lists and settings are kept. The page reloads by itself when the update is done.</div></div>';
	h += ghBox(s);
	h += '<div class="box"><h3>Option 2: upload installer file</h3><div class="muted mb1">Choose <span class="mono">divui-install.sh</span> from your phone or computer (for example when the router can\'t reach GitHub).</div>';
	h += '<input type="file" id="up-file" style="color:#fff"/><div class="row mt1"><button class="btn g" onclick="updFromFile()">Upload and install</button></div></div>';
	h += '<div id="up-prog"></div>';
	return h;
}
// Option 1: the router downloads the newest DivUI from GitHub itself
var GH_REPO = 'https://github.com/DivTeam2/DivUI';
function ghBox(s) {
	var g = String(s.gh || '').split('|'), latest = g[0] || '', when = +g[1] || 0, err = g[2] || '';
	var newer = latest && verGt(latest, s.addon);
	var h = '<div class="box"><h3>Option 1: update from GitHub</h3><div class="muted mb2">The router downloads the newest DivUI from <a href="' + GH_REPO + '" target="_blank" rel="noopener" class="sm">' + GH_REPO.replace('https://', '') + '</a> and installs it. Needs the router to be online.</div>';
	if (err) h += '<div class="msg bad db mb2">Last check failed: ' + esc(err) + '</div>';
	else if (latest) h += '<div class="mb2">' + (newer ? '<span class="pill strict">Update available</span> DivUI <b>' + esc(latest) + '</b> (you have ' + esc(s.addon) + ')' : '<span class="ok">You have the newest version (' + esc(s.addon) + ').</span>') + (when ? ' <span class="muted sm">Checked ' + esc(clockAt(when * 1000)) + '</span>' : '') + '</div>';
	h += '<div class="row"><button class="btn" onclick="run(\'ghcheck\',\'-\',\'-\',\'Checking GitHub…\')">Check for updates</button>';
	if (newer) h += '<button class="btn g" onclick="ghUpdate(\'' + jq(latest) + '\')">Install DivUI ' + esc(latest) + '</button>';
	return h + '</div></div>';
}
function verGt(a, b) {
	var x = String(a).split('.'), y = String(b).split('.');
	for (var i = 0; i < Math.max(x.length, y.length); i++) { var p = +x[i] || 0, q = +y[i] || 0; if (p !== q) return p > q; }
	return false;
}
function ghUpdate(v) {
	ask('Download DivUI ' + v + ' from GitHub and install it now? Your lists and settings are kept.', { ok: 'Install' }).then(function (o) {
		if (!o) return;
		run('ghupdate', '-', '-', 'Downloading DivUI ' + v + ' from GitHub…').then(function (st) {
			if (st && st.req.ok) { var p = el('up-prog'); if (p) p.innerHTML = '<div class="box">Installing… the page will reload.</div>'; setTimeout(function () { location.reload(); }, 20000); }
		});
	});
}
function b64FromBytes(u8) {
	var bin = '', i, CH = 0x8000;
	for (i = 0; i < u8.length; i += CH) bin += String.fromCharCode.apply(null, u8.subarray(i, i + CH));
	return btoa(bin);
}
function extractB64(text) {
	var lines = text.split(/\r?\n/).map(function (l) { return l.trim(); }).filter(function (l) { return /^[A-Za-z0-9+\/=]{8,}$/.test(l); });
	return lines.join('');
}
function updFromFile() {
	var f = el('up-file').files[0];
	if (!f) { showMsg('bad', 'Choose a file first.'); return; }
	f.arrayBuffer().then(function (buf) {
		var u8 = new Uint8Array(buf);
		if (u8[0] === 0x1f && u8[1] === 0x8b) return uploadB64(b64FromBytes(u8), 'gz');
		var text = new TextDecoder().decode(u8);
		if (/^#!\/bin\/sh/.test(text)) {
			if (window.CompressionStream) {
				return new Response(new Blob([u8]).stream().pipeThrough(new CompressionStream('gzip'))).arrayBuffer()
					.then(function (gz) { return uploadB64(b64FromBytes(new Uint8Array(gz)), 'gz'); });
			}
			return uploadB64(b64FromBytes(u8), 'raw');
		}
		var b = extractB64(text);
		if (/^H4sI/.test(b)) return uploadB64(b, 'gz');
		showMsg('bad', 'That file is not a DivUI installer.');
	});
}
function uploadB64(b, kind, finishOp, done) {
	finishOp = finishOp || 'up_finish';
	if (DV.busy) { waitIdle(0).then(function () { if (!DV.busy) uploadB64(b, kind, finishOp, done); }); return; }
	// big pieces first; if the router does not take them, drop to the size that always works
	var size = 2900, SAFE = 1800, pos = 0, tries = 0, t0 = Date.now(), np = 0, tPost = 0;
	// a second piece rides along in its own setting, as long as all settings stay well under the router's 8 KB
	var room = 7400 - JSON.stringify(Object.assign({}, custom_settings, { divui_cmd: '', divui_d1: '' })).length - 3000;
	var dbl = Math.min(2900, room > 600 ? room : 0);
	setBusy(true, 'Uploading update…');
	var prog = function (t) { var p = el('up-prog'); if (p) p.innerHTML = '<div class="box">' + t + '</div>'; };
	function next() {
		if (pos >= b.length) return Promise.resolve();
		var part = b.substr(pos, size), part2 = dbl && size > SAFE ? b.substr(pos + part.length, dbl) : '';
		var left = '';
		if (np > 1) { var per = (Date.now() - t0) / np, rest = Math.ceil((b.length - pos) / (size + (part2 ? dbl : 0))); left = ' · about ' + Math.max(1, Math.round(per * rest / 60000)) + ' min left · ' + (per / 1000).toFixed(1) + ' s per piece'; }
		prog('Uploading… ' + Math.round(pos * 100 / b.length) + '%' + left + '<div class="gauge"><div style="width:' + Math.round(pos * 100 / b.length) + '%;background:#2E9E5B"></div></div>');
		var ts = Date.now();
		return send('up_chunk', '-', pos + ':' + part, size > SAFE ? 40 : 150, function () { tPost += Date.now() - ts; }, part2).then(function (st) {
			np++;
			if (st.req.ok) {
				var want = pos + part.length + part2.length;
				// an older router script ignores the second piece: carry on from what it stored
				if (part2 && typeof st.n === 'number' && st.n !== want) { dbl = 0; pos = st.n >= pos && st.n <= want ? st.n : pos + part.length; }
				else pos = want;
				tries = 0; return next();
			}
			// the router has a different amount stored: carry on from there with safe pieces
			if (typeof st.n === 'number' && st.n >= 0 && st.n <= b.length) { pos = st.n; size = SAFE; if (++tries > 5) throw new Error('The upload keeps getting out of step. Reload the page and try again.'); return next(); }
			throw new Error('The upload got out of step. Reload the page and try again.');
		}, function (e) {
			if (e.noAck && dbl) { dbl = 0; return next(); }
			if (e.noAck && size > SAFE) { size = SAFE; return next(); }
			throw e;
		});
	}
	send('up_begin', '-', '-').then(next).then(function () { return send(finishOp, kind, String(b.length)); }).then(function (st) {
		setBusy(false);
		var tt = (Date.now() - t0) / 1000, sum = ' Upload: ' + Math.round(tt) + ' s, ' + np + ' pieces, ' + (np ? (tt / np).toFixed(1) : 0) + ' s each (sending ' + (np ? (tPost / np / 1000).toFixed(1) : 0) + ' s, router ' + (np ? ((tt * 1000 - tPost) / np / 1000).toFixed(1) : 0) + ' s).';
		try { console.log('DivUI' + sum); } catch (e) {}
		showMsg(st.req.ok ? 'ok' : 'bad', st.req.msg + sum);
		if (done) { prog(''); done(st); return Promise.all([loadLists(), fetchSources(), fetchServices()]).then(render); }
		if (st.req.ok) { prog('Installing… the page will reload.'); setTimeout(function () { location.reload(); }, 15000); }
		else prog('');
	}).catch(function (e) { setBusy(false); showMsg('bad', e.message); prog(''); });
}

function initial() {
	try { localStorage.removeItem('divui-phone'); } catch (e) {}
	show_menu();
	render();
	DV.tab = tabFromHash(); DV.lastIn[groupOf(DV.tab)[0]] = DV.tab;
	findBase().then(function () {
		var s0 = DV.st0; DV.st0 = null;
		// show what the router saved last time straight away, then bring it up to date quietly
		if (s0 && !s0.broken && s0.div && s0.req) {
			DV.st = s0;
			return Promise.all([loadLists(), fetchSources(), fetchServices(), loadDevices(), loadAlerts()]).then(function () {
				goNow(DV.tab);
				var sub = el('dv-sub'); if (sub) sub.textContent += ' · checking for changes…';
				return run('refresh', '-', '-', null);
			});
		}
		return run('refresh', '-', '-', 'Connecting to Diversion…').then(function () { return loadDevices(); }).then(function () { goNow(DV.tab); });
	}).then(function () { if (DV.src && DV.src.updating) watchJob(); });
}
window.DV_LOADED = true;
DIVUI_JS_EOF
cat > "$DIR/divui.css" <<'DIVUI_CSS_EOF'
/* DivUI 4.1 design tokens: Merlin teal-grey base, one type scale (12/13/14/16/20/24), 4/8px corners, 8px spacing */
#dv{--page:#121A1F;--surface:#1C272E;--surface-2:#24323A;--line:#344751;--ctl:#24323A;--ctl-hi:#2F414B;--ctl-line:#4E6672;
	--text:#F1F5F7;--muted:#A9BBC3;--accent:#2DD4BF;--amber:#FBBF24;--blue:#60A5FA;--rose:#FB7185;--green:#34D399;
	--ok:#34D399;--warn:#FBBF24;--bad:#F87171;--title:#F1F5F7;--focus:#FDE68A;--primary:#0F766E;--primary-hi:#0D8577;
	--r-sm:4px;--r-md:8px;--r-pill:999px;--s1:4px;--s2:8px;--s3:12px;--s4:16px;
	--fs-xs:12px;--fs-sm:13px;--fs-md:14px;--fs-lg:16px;--fs-xl:20px;--fs-2xl:24px;
	background:var(--page);border-radius:12px;padding:14px;
	color:var(--text);font-family:system-ui,-apple-system,"Segoe UI",Roboto,Arial,sans-serif;font-size:var(--fs-md);line-height:1.45;color-scheme:dark;
	-webkit-tap-highlight-color:rgba(255,210,122,.25)}
#dv .box,#dv .card,#dv .pcard,#dv .pausebar,#dv .hero,#dv dialog{--muted:#A9BBC3}
#dv *{box-sizing:border-box}
#dv :focus-visible{outline:2px solid var(--focus);outline-offset:2px}
#dv :focus:not(:focus-visible){outline:none}
#dv .skip{position:absolute;left:-9999px;top:0;background:var(--focus);color:#000;padding:var(--s2) var(--s3);border-radius:var(--r-sm);z-index:50}
#dv .skip:focus{left:var(--s2)}
#dv h1.formfonttitle{font-size:var(--fs-xl)}
#dv .hd{display:flex;align-items:center;justify-content:space-between;gap:var(--s2);margin:2px 0 var(--s2)}
#dv .sub{color:var(--muted);font-size:var(--fs-xs)}
#dv .sm{font-size:var(--fs-xs)}
/* tabs: section row + sub row */
#dv .tabs{display:flex;gap:var(--s1);background:var(--surface);padding:var(--s1);border-radius:10px;margin:var(--s2) 0 0;flex-wrap:wrap;border:1px solid var(--line)}
#dv .tab{font:inherit;font-weight:600;padding:var(--s2) var(--s4);cursor:pointer;background:transparent;border:0;border-radius:var(--r-md);color:var(--muted);min-height:38px;flex:1 1 auto}
#dv .tab:hover{background:var(--surface-2);color:#fff}
#dv .tab.on{background:var(--primary);color:#fff;box-shadow:0 2px 8px rgba(15,118,110,.45)}
#dv .subtabs{display:flex;gap:var(--s4);flex-wrap:wrap;border-bottom:1px solid var(--line);padding:0 var(--s2);margin:var(--s2) 0 var(--s3)}
#dv .stab{font:inherit;font-size:var(--fs-sm);font-weight:600;padding:var(--s2) 2px;border:0;border-bottom:3px solid transparent;background:transparent;color:var(--muted);cursor:pointer;min-height:36px;margin-bottom:-1px}
#dv .stab:hover{color:#fff;border-bottom-color:var(--line)}
#dv .stab.on{color:var(--accent);border-bottom-color:var(--accent)}
#dv .tabs+#dv .box,#dv .tabs~.hero{margin-top:var(--s3)}
/* status line */
#dv .hero{display:flex;align-items:center;gap:var(--s3);background:linear-gradient(135deg,#0E3B34,#13302E);border:1px solid #1F6B5E;border-radius:12px;padding:var(--s4);margin:var(--s3) 0}
#dv .hero.warn{background:linear-gradient(135deg,#3D3112,#2B2412);border-color:#7A5E1A}
#dv .hero.bad{background:linear-gradient(135deg,#43191C,#2E1517);border-color:#7F2A30}
#dv .hero .dot{width:14px;height:14px;border-radius:50%;flex:none;background:var(--ok);box-shadow:0 0 0 4px rgba(124,219,138,.18)}
#dv .hero.warn .dot{background:var(--warn);box-shadow:0 0 0 4px rgba(255,213,79,.18)}
#dv .hero.bad .dot{background:var(--bad);box-shadow:0 0 0 4px rgba(255,138,128,.18)}
#dv .hero-w{font-size:var(--fs-2xl);font-weight:800;letter-spacing:-.2px}
#dv .hero.ok .hero-w{color:var(--green)}#dv .hero.warn .hero-w{color:var(--amber)}#dv .hero.bad .hero-w{color:var(--bad)}
#dv .hero-f{color:var(--muted);font-size:var(--fs-sm);font-variant-numeric:tabular-nums}
/* cards and boxes */
#dv .cards{display:grid;grid-template-columns:repeat(auto-fit,minmax(160px,1fr));gap:var(--s2);margin-bottom:var(--s3)}
#dv .card{background:var(--surface);border:1px solid var(--line);border-top:3px solid var(--line);border-radius:10px;padding:var(--s3) var(--s4);min-width:0}
#dv .card.t-teal{border-top-color:var(--accent)}#dv .card.t-amber{border-top-color:var(--amber)}#dv .card.t-blue{border-top-color:var(--blue)}#dv .card.t-rose{border-top-color:var(--rose)}#dv .card.t-green{border-top-color:var(--green)}
#dv .kpi .v{font-size:28px;font-weight:800;line-height:1.15}
#dv .k{color:var(--muted);font-size:var(--fs-xs);text-transform:uppercase;letter-spacing:.4px}
#dv .v{font-size:var(--fs-xl);font-weight:700;margin-top:3px;overflow-wrap:anywhere;font-variant-numeric:tabular-nums}
#dv .ok{color:var(--ok)}#dv .bad{color:var(--bad)}#dv .warn{color:var(--warn)}#dv .v.acc{color:var(--accent)}#dv .v.amb{color:var(--amber)}#dv .v.blu{color:var(--blue)}
#dv .box{background:var(--surface);border:1px solid var(--line);border-radius:12px;padding:var(--s4);margin-bottom:var(--s4)}
#dv .box h3{margin:calc(-1 * var(--s1)) 0 var(--s3);padding-bottom:var(--s2);border-bottom:1px solid var(--line);font-size:var(--fs-lg);font-weight:700;color:var(--title);text-wrap:balance;display:flex;align-items:center;gap:var(--s2)}
#dv .box h3:before{content:"";width:4px;height:18px;border-radius:2px;background:var(--accent);flex:none}
#dv .box.alertbox{border-left:4px solid var(--amber)}
#dv details summary{cursor:pointer;color:var(--muted);font-size:var(--fs-sm)}
#dv .row{display:flex;gap:var(--s2);align-items:center;flex-wrap:wrap}
#dv .row>*{min-width:0}
/* controls */
#dv input.in,#dv select,#dv input[type=time]{font:inherit;font-size:var(--fs-sm);background:#0E151A;color:#fff;border:1px solid var(--ctl-line);min-height:34px;padding:0 var(--s2);border-radius:var(--r-md)}
#dv input.in:focus,#dv select:focus,#dv textarea:focus{border-color:var(--accent)}
#dv select option{background:var(--surface);color:#fff}
#dv textarea{font-family:ui-monospace,Menlo,Consolas,monospace;font-size:var(--fs-sm);width:100%;height:72px;background:#0E151A;color:#fff;border:1px solid var(--ctl-line);border-radius:var(--r-sm);padding:var(--s2)}
#dv .btn{font:inherit;font-size:var(--fs-sm);font-weight:600;background:transparent;color:#E2ECEF;border:1px solid var(--ctl-line);border-radius:var(--r-md);padding:7px var(--s4);cursor:pointer;min-height:34px;touch-action:manipulation;transition:background-color .15s,border-color .15s,color .15s}
#dv .btn:hover{background:var(--surface-2);border-color:#7B98A5;color:#fff}
#dv .btn:active{transform:translateY(1px)}
#dv .btn.g{background:var(--primary);border-color:var(--primary);color:#fff}#dv .btn.g:hover{background:var(--primary-hi);border-color:var(--primary-hi)}
#dv .btn.r{background:transparent;border-color:#B4474F;color:#FCA5A5}#dv .btn.r:hover{background:#7F1D24;color:#fff}
#dv .btn.s{padding:3px var(--s2);font-size:var(--fs-xs);min-height:28px}
#dv .btn[disabled]{opacity:.45;cursor:default;transform:none}
#dv .list{max-height:360px;overflow:auto;border:1px solid var(--surface-2);border-radius:var(--r-sm);margin-top:var(--s2);overscroll-behavior:contain}
#dv .it{display:flex;align-items:center;gap:var(--s2);padding:var(--s1) var(--s2);border-bottom:1px solid var(--surface-2);font-family:ui-monospace,Menlo,Consolas,monospace;font-size:var(--fs-xs)}
#dv .it:hover{background:var(--surface-2)}#dv .it .d{flex:1;overflow-wrap:anywhere}
#dv .msg{padding:var(--s2) var(--s3);border-radius:var(--r-sm);margin:6px 0 10px;display:none}
#dv .msg.ok{display:block;background:#0E3B2C;color:#BBF7D0;border-left:4px solid var(--green)}
#dv .msg.bad{display:block;background:#43191C;color:#FECACA;border-left:4px solid var(--bad)}
#dv .msg.info{display:block;background:#132F45;color:#DBEAFE;border-left:4px solid var(--blue)}
#dv .verdict{font-size:var(--fs-xl);font-weight:700;margin:6px 0}
#dv table.t{width:100%;border-collapse:collapse;font-size:var(--fs-sm);font-variant-numeric:tabular-nums}
#dv table.t td{padding:5px 6px;border-bottom:1px solid var(--surface-2)}
#dv table.t td.n{text-align:right;color:var(--muted);width:60px}
#dv .tw{overflow-x:auto}
#dv .pcard{border:1px solid var(--line);border-radius:var(--r-md);padding:var(--s3);margin:var(--s2) 0;background:#2B3A3F}
#dv .pcard.strict{border-left:4px solid #E0A33A}#dv .pcard.open{border-left:4px solid #6FA8DC}#dv .pcard.normal{border-left:4px solid #6C7A7E}
#dv .pill{display:inline-block;padding:2px var(--s2);border-radius:var(--r-pill);font-size:var(--fs-xs);font-weight:700}
#dv .pill.strict{background:#5A4520;color:#F5C76B}#dv .pill.open{background:#20405A;color:#9CC7EE}#dv .pill.normal{background:var(--surface-2);color:#C8D3D6}
#dv .dirty{color:#F5C76B;font-size:var(--fs-sm)}
#dv .dev-sel{min-width:140px}
#dv .muted{color:var(--muted)}
#dv .mono{font-family:ui-monospace,Menlo,Consolas,monospace;font-size:var(--fs-xs);overflow-wrap:anywhere}
#dv .two{display:grid;grid-template-columns:1fr 1fr;gap:var(--s3)}
#dv .src{display:flex;gap:10px;align-items:flex-start;padding:9px 4px;border-bottom:1px solid var(--surface-2)}
#dv .src:last-child{border-bottom:0}#dv .src .bd{flex:1;min-width:0}#dv .src .nm{font-weight:700}
#dv .badge{display:inline-block;font-size:var(--fs-xs);padding:1px 6px;border-radius:var(--r-pill);margin-left:6px;vertical-align:middle;background:var(--ctl);color:#E0E8EA;font-weight:400}
#dv .badge.rec{background:#2E7D4F}#dv .badge.al{background:#2F5E8A}#dv .badge.w{background:#5E5A2A}
#dv .sw{position:relative;width:40px;height:22px;flex:none;margin-top:2px}
#dv .sw input{position:absolute;opacity:0;inset:0;margin:0;cursor:pointer}
#dv .sw span{position:absolute;inset:0;background:var(--ctl);border-radius:var(--r-pill);pointer-events:none;transition:background-color .2s}
#dv .sw span:before{content:"";position:absolute;width:18px;height:18px;left:2px;top:2px;background:#fff;border-radius:50%;transition:transform .2s}
#dv .sw input:checked+span{background:#2E9E5B}#dv .sw input:checked+span:before{transform:translateX(18px)}
#dv .sw input:focus-visible+span{outline:2px solid var(--focus);outline-offset:2px}
#dv .sw input:disabled+span{opacity:.5}
#dv .gauge{height:10px;background:var(--surface-2);border-radius:var(--r-pill);overflow:hidden;margin:6px 0}
#dv .gauge div{height:100%;border-radius:var(--r-pill)}
#dv .svbar{position:sticky;top:0;z-index:5;background:var(--page);padding:var(--s2) 0;border-bottom:1px solid var(--surface);margin-bottom:10px}
#dv .svgrid{display:grid;grid-template-columns:repeat(auto-fill,minmax(168px,1fr));gap:var(--s1) var(--s2)}
#dv .svit{display:flex;align-items:center;gap:6px;padding:7px 8px;border-radius:var(--r-md);cursor:pointer;user-select:none;font-size:var(--fs-sm);border:1px solid var(--line);background:#17222A}
#dv .svit:hover{background:var(--surface-2);border-color:#4E6672}
#dv .svit.on{background:#3B1519;border-color:#B4474F;color:#FFE4E6}
#dv .svit input{accent-color:#F43F5E}
#dv .svit.chg{border-color:var(--title)}
#dv .svit input{margin:0}
#dv .svit .nm2{flex:1;line-height:1.25;min-width:0}
#dv .svit .p,#dv .svit .l{font:inherit;font-size:var(--fs-xs);padding:0 6px;border-radius:var(--r-pill);border:0;cursor:pointer;line-height:18px}
#dv .svit .p{background:#6B5A2A;color:#FFE9A8}#dv .svit .l{background:#2F5E8A;color:#D5EBF7}
#dv .svhd{display:flex;align-items:center;justify-content:space-between;gap:var(--s2);flex-wrap:wrap;margin-bottom:var(--s3);padding-bottom:var(--s2);border-bottom:1px solid var(--line)}
#dv .svhd h3{border:0;padding:0;margin:0}
#dv .svhd a{color:var(--title);font-size:var(--fs-xs);margin-left:var(--s2);cursor:pointer;text-decoration:underline}
#dv .pausebar{display:flex;align-items:center;gap:var(--s2);flex-wrap:wrap;background:var(--surface);border:1px solid var(--line);border-left:4px solid var(--amber);border-radius:12px;padding:var(--s3) var(--s4);margin-bottom:var(--s3)}
#dv .pausebar.on{background:#3D3112;border-color:#7A5E1A}
#dv .pausegrid{display:grid;grid-template-columns:repeat(auto-fill,minmax(88px,1fr));gap:var(--s2);margin-top:var(--s2)}
#dv .day{display:inline-block;padding:3px var(--s2);border-radius:var(--r-pill);background:var(--surface-2);color:#C8D3D6;cursor:pointer;font-size:var(--fs-xs);margin:2px;user-select:none}
#dv .day.on{background:#2E9E5B;color:#fff}
#dv .lg td{font-size:var(--fs-sm);padding:3px 6px;border-bottom:1px solid var(--surface-2);vertical-align:middle}
#dv .lg .st{font-size:var(--fs-xs);padding:1px 6px;border-radius:var(--r-pill)}
#dv .lg .st.blocked{background:#9A3B36}#dv .lg .st.ok{background:#2E7D4F}#dv .lg .st.cached{background:#2F5E8A}
#dv .hc{display:flex;gap:10px;padding:7px 4px;border-bottom:1px solid var(--surface-2)}
#dv .hc .ic{width:18px;text-align:center;font-weight:700}
#dv .hc .tt{font-weight:700;min-width:140px}
#dv .mt0{margin-top:4px}#dv .mt1{margin-top:6px}#dv .mt2{margin-top:8px}#dv .mt3{margin-top:10px}#dv .mb1{margin-bottom:6px}#dv .mb2{margin-bottom:8px}#dv .mb3{margin-bottom:10px}#dv .my1{margin:6px 0}#dv .m0{margin:0}#dv .jb{justify-content:space-between}#dv .g6{gap:6px}#dv .g8{gap:8px}#dv .fw{flex-wrap:wrap}#dv .db{display:block}#dv .f1{flex:1}#dv .fwn{font-weight:400}#dv .pt2{padding-top:8px}#dv .py2{padding:8px 0}#dv .bt{border-top:1px solid var(--surface-2)}
/* dialog */
#dv dialog{background:var(--surface);color:#fff;border:1px solid var(--line);border-radius:var(--r-md);padding:var(--s4);max-width:min(440px,92vw);overscroll-behavior:contain}
#dv dialog::backdrop{background:rgba(0,0,0,.55)}
#dv dialog h3{margin:0 0 var(--s2);font-size:var(--fs-lg);color:var(--title)}
#dv dialog p{margin:0 0 var(--s3);white-space:pre-line;color:#E6EEF0}
#dv dialog input.in{width:100%;margin-bottom:var(--s3)}
#dv .dlg-b{justify-content:flex-end}
/* touch screens: 44px targets */
@media (pointer:coarse){
	#dv .btn,#dv .tab,#dv .stab,#dv input.in,#dv select,#dv input[type=time]{min-height:44px}
	#dv .btn.s{min-height:40px;padding:6px var(--s3)}
	#dv .svit{padding:10px 8px}
}
@media (max-width:640px){
	#dv .two{grid-template-columns:1fr}
	#dv .cards{grid-template-columns:repeat(2,minmax(0,1fr))}
	#dv .tabs{display:grid;grid-template-columns:repeat(5,minmax(0,1fr));gap:3px}
	#dv .tab{padding:var(--s2) 2px;font-size:var(--fs-sm);text-align:center}
	#dv .subtabs{overflow-x:auto;flex-wrap:nowrap;overscroll-behavior-x:contain}
	#dv .stab{white-space:nowrap}
	#dv .hero-w{font-size:var(--fs-lg)}
	#dv .hc{flex-wrap:wrap}#dv .hc .tt{min-width:0}
}
@media (prefers-reduced-motion:reduce){#dv *,#dv *:before{transition:none!important;animation:none!important}#dv .btn:active{transform:none}}
#dv .row>h3{flex:1;margin:0}
/* 4.2: family cards on the Dashboard */
#dv .kids{display:grid;grid-template-columns:repeat(auto-fit,minmax(230px,1fr));gap:var(--s2)}
#dv .kid{background:var(--surface-2);border:1px solid var(--line);border-left:4px solid var(--green);border-radius:10px;padding:var(--s3)}
#dv .kid.warn{border-left-color:var(--amber)}#dv .kid.bad{border-left-color:var(--rose)}
#dv .kid-n{font-size:var(--fs-lg)}
#dv .kid-s{font-size:var(--fs-md);font-weight:700;margin:6px 0 2px}
#dv .kid.ok .kid-s{color:var(--green)}#dv .kid.warn .kid-s{color:var(--amber)}#dv .kid.bad .kid-s{color:var(--rose)}
#dv .kid select{flex:1;min-width:110px}
#dv .btn.lnk{border:0;background:none;color:var(--accent);padding:0 4px;min-height:0;font-size:var(--fs-xs);text-decoration:underline}
#dv details>summary{cursor:pointer;font-weight:700;padding:6px 0}
#dv .box a.sm{color:var(--accent);font-weight:600}
DIVUI_CSS_EOF
chmod 755 "$DIR/divui.sh"
sh "$DIR/divui.sh" install
