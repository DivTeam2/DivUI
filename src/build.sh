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
