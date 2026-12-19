#!/bin/sh
# DivUI - WITHDRAWN
echo "============================================================"
echo "  DivUI has been WITHDRAWN and cannot be installed right now."
echo "============================================================"
echo "  DivUI changed things that belong to Diversion (its dnsmasq"
echo "  settings, query logging and list files). It is being"
echo "  reworked so it no longer touches anything Diversion owns."
echo ""
echo "  Nothing was changed on your router."
echo "  Details: https://github.com/DivTeam2/DivUI"
echo ""
echo "  If DivUI is already installed, you can remove it with:"
echo "    sh /jffs/addons/divui/divui.sh uninstall"
echo "  Then restart DNS (or reboot) so Diversion's own settings"
echo "  are back as Diversion set them:  service restart_dnsmasq"
echo "============================================================"
exit 1
