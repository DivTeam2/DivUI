#!/bin/sh
out=${OUT:-divui-install.sh}
{
cat <<'H'
#!/bin/sh
# DivUI - web interface for Diversion on Asuswrt-Merlin
# Install or update:  sh divui-install.sh
# Uninstall:          sh /jffs/addons/divui/divui.sh uninstall
DIR=/jffs/addons/divui
if [ "$1" = "uninstall" ]; then [ -x "$DIR/divui.sh" ] && sh "$DIR/divui.sh" uninstall; exit; fi
H
V=$(grep -m1 '^VERSION=' divui.sh | cut -d'"' -f2)
echo "DIVUI_NEW=\"$V\""
cat <<'H'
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
H
cat divui.sh
echo "DIVUI_SH_EOF"
echo "cat > \"\$DIR/catalog.txt\" <<'DIVUI_CAT_EOF'"
cat catalog.txt
echo "DIVUI_CAT_EOF"
# LITE=1: an update that leaves the service catalogue and maker table on the router as they are
if [ -z "$LITE" ] || [ ! -f .shipped_svc ] || ! cmp -s services.txt .shipped_svc; then
echo "cat > \"\$DIR/services.txt\" <<'DIVUI_SVC_EOF'"
cat services.txt
echo "DIVUI_SVC_EOF"
fi
if [ -z "$LITE" ] || [ ! -f .shipped_oui ] || ! cmp -s oui.txt .shipped_oui; then
echo "cat > \"\$DIR/oui.txt\" <<'DIVUI_OUI_EOF'"
cat oui.txt
echo "DIVUI_OUI_EOF"
fi
V=$(grep -m1 '^VERSION=' divui.sh | cut -d'"' -f2)
echo "cat > \"\$DIR/divui.asp\" <<'DIVUI_ASP_EOF'"
sed "s/__DIVUI_VER__/$V/g" divui.asp
echo "DIVUI_ASP_EOF"
# LITE=1 leaves an unchanged script or stylesheet on the router as it is
# the stylesheet travels inside the script: the router will not serve .css files from DivUI's folder
{ printf 'window.DV_CSS = `'; cat divui.css; printf '`;\n'; cat divui.js; } > .built_js
if [ -z "$LITE" ] || [ ! -f .shipped_js ] || ! cmp -s .built_js .shipped_js; then
echo "cat > \"\$DIR/divui.js\" <<'DIVUI_JS_EOF'"
cat .built_js
echo "DIVUI_JS_EOF"
fi
if [ -z "$LITE" ] || [ ! -f .shipped_css ] || ! cmp -s divui.css .shipped_css; then
echo "cat > \"\$DIR/divui.css\" <<'DIVUI_CSS_EOF'"
cat divui.css
echo "DIVUI_CSS_EOF"
fi
cat <<'H'
chmod 755 "$DIR/divui.sh"
sh "$DIR/divui.sh" install
H
} > $out
chmod +x $out
