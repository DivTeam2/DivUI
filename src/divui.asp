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
<link rel="stylesheet" type="text/css" href="/ext/divui/divui.css?v=__DIVUI_VER__" onerror="this.onerror=null;this.href='/user/divui/divui.css?v=__DIVUI_VER__'"/>
<script>
var custom_settings = <% get_custom_settings(); %>;
function initial() { show_menu(); var b = document.getElementById('dv-body'); if (b) b.innerHTML = '<div class="box">DivUI\'s page files are missing. In SSH run: <b>/jffs/addons/divui/divui.sh mount</b></div>'; }
</script>
<script src="/ext/divui/divui.js?v=__DIVUI_VER__"></script>
<script>if (!window.DV_LOADED) document.write('<script src="/user/divui/divui.js?v=__DIVUI_VER__"><\/script>');</script>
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
