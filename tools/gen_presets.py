#!/usr/bin/env python3
"""Writes export_presets.cfg (run from the project root: python3 tools/gen_presets.py).
Presets: "Web" (main pack: engine, screens, first theme without music), "Android" (everything),
and web packs: "Pack <id>" (theme art, sfx, faces) and "Music <id>", loaded on demand by app/packs.gd."""
import json, os, glob

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
themes = []
for p in glob.glob(os.path.join(ROOT, "themes", "*", "theme.json")):
    d = json.load(open(p))
    themes.append((d.get("order", 99), os.path.basename(os.path.dirname(p))))
themes = [t for _, t in sorted(themes)]
first = themes[0]

COMMON_EXCLUDE = ["tools/*", "design/*", "docs/*", "art4k/*", "build/*", "web/*", "audio/src/*", "audio/rejected/*",
                  "*.md", "*.py", "*.sh"]
FACES = "themes/*/faces/*, themes/*/faces/large/*"

def pat(items):
    return ", ".join(items)

def files_of(theme):
    out = []
    tdir = os.path.join(ROOT, "themes", theme)
    for f in sorted(os.listdir(tdir)):
        if f.endswith((".jpg", ".png", ".ttf")) and f != "thumb.jpg":
            out.append("res://themes/%s/%s" % (theme, f))
    adir = os.path.join(ROOT, "audio", theme)
    for f in sorted(os.listdir(adir)):
        if f.endswith(".ogg") and not f.startswith("music_"):
            out.append("res://audio/%s/%s" % (theme, f))
    return out

def music_of(theme):
    adir = os.path.join(ROOT, "audio", theme)
    return ["res://audio/%s/%s" % (theme, f) for f in sorted(os.listdir(adir)) if f.startswith("music_") and f.endswith(".ogg")]

presets = []

def web_options(shell=True):
    o = {
        "custom_template/debug": '""', "custom_template/release": '""',
        "variant/extensions_support": "false", "variant/thread_support": "false",
        "vram_texture_compression/for_desktop": "true", "vram_texture_compression/for_mobile": "false",
        "html/export_icon": "true",
        "html/custom_html_shell": '"res://web/shell.html"' if shell else '""',
        "html/head_include": '""', "html/canvas_resize_policy": "2", "html/focus_canvas_on_start": "true",
        "html/experimental_virtual_keyboard": "false",
        "progressive_web_app/enabled": "false",
    }
    return o

# 0: Web main pack
other = [t for t in themes if t != first]
# Playing with friends is for the Android app only: the browser export holds none of net/, online/ and relay/ (nothing may ever listen or call out there)
excl = list(COMMON_EXCLUDE) + ["audio/*/music_*", "net/*", "online/*", "relay/*"]
for t in other:
    excl += ["themes/%s/%s_*" % (t, t), "themes/%s/*.ttf*" % t, "themes/%s/faces/*" % t, "audio/%s/*" % t]
presets.append(dict(name="Web", platform="Web", runnable="true", export_filter="all_resources", files=[],
                    include=FACES, exclude=pat(excl), path="build/web/index.html", options=web_options()))
# 1: Android
# nothing from relay/ is shipped (it has a .gdignore); the address of the owner's relay reaches the app as net/relay_address.gd,
# which the owner's deploy script writes (ignored by Git) and which goes in with the rest of net/
ANDROID_EXCLUDE = list(COMMON_EXCLUDE) + ["relay/*"]
presets.append(dict(name="Android", platform="Android", runnable="true", export_filter="all_resources", files=[],
                    include=FACES, exclude=pat(ANDROID_EXCLUDE), path="build/android/twentynine.apk", options={
    "custom_template/debug": '""', "custom_template/release": '""',
    "gradle_build/use_gradle_build": "false",
    "architectures/armeabi-v7a": "false", "architectures/arm64-v8a": "true", "architectures/x86": "false", "architectures/x86_64": "false",
    "version/code": "7", "version/name": '"1.4.1"',
    "package/unique_name": '"me.serverscape.twentynine"', "package/name": '"Twenty-Nine"',
    "package/signed": "true", "package/app_category": "2", "package/retain_data_on_uninstall": "false",
    "package/exclude_from_recents": "false",
    "launcher_icons/main_192x192": '"res://res/icon/icon_192.png"',
    "launcher_icons/adaptive_foreground_432x432": '"res://res/icon/icon_fg_432.png"',
    "launcher_icons/adaptive_background_432x432": '"res://res/icon/icon_bg_432.png"',
    "keystore/debug": '""', "keystore/debug_user": '""', "keystore/debug_password": '""',
    "keystore/release": '""', "keystore/release_user": '""', "keystore/release_password": '""',
    "screen/immersive_mode": "true",
    "user_data_backup/allow": "false",
    "graphics/opengl_debug": "false",
    "xr_features/xr_mode": "0",
    # exactly these four, and nothing else: local network play (TCP + UDP broadcast on the same Wi-Fi) and the multicast lock
    "permissions/internet": "true",
    "permissions/access_network_state": "true",
    "permissions/access_wifi_state": "true",
    "permissions/change_wifi_multicast_state": "true",
}))
# 2b: Linux desktop build for the checks that need an exported (not editor) game: the debug drivers in tools/*.gd are part of it, so it is never shipped
LINUX_EXCLUDE = [x for x in COMMON_EXCLUDE if x != "tools/*"] + ["relay/*", "tools/*.cjs"]
presets.append(dict(name="Linux test", platform="Linux", runnable="false", export_filter="all_resources", files=[],
                    include=FACES, exclude=pat(LINUX_EXCLUDE), path="build/linux-test/twentynine.x86_64", options={
    "custom_template/debug": '""', "custom_template/release": '""',
    "binary_format/embed_pck": "false", "binary_format/architecture": '"x86_64"',
    "texture_format/s3tc_bptc": "true", "texture_format/etc2_astc": "false",
}))
# 2c: the browser build with the debug drivers (tools/*.gd) for the checks in a real browser; packs/ come from the normal build (never shipped)
presets.append(dict(name="Web test", platform="Web", runnable="false", export_filter="all_resources", files=[],
                    include=FACES, exclude=pat([x for x in excl if x != "tools/*"] + ["tools/*.cjs"]), path="build/web-test/index.html", options=web_options()))
# packs
for t in other:
    presets.append(dict(name="Pack " + t, platform="Web", runnable="false", export_filter="resources", files=files_of(t),
                        include="themes/%s/faces/*, themes/%s/faces/large/*" % (t, t), exclude="", path="build/web/packs/%s.pck" % t,
                        options=web_options(False)))
for t in themes:
    presets.append(dict(name="Music " + t, platform="Web", runnable="false", export_filter="resources", files=music_of(t),
                        include="", exclude="", path="build/web/packs/music-%s.pck" % t, options=web_options(False)))

out = []
for i, p in enumerate(presets):
    out.append("[preset.%d]\n" % i)
    out.append('name="%s"\nplatform="%s"\nrunnable=%s\nadvanced_options=false\ndedicated_server=false\ncustom_features=""\n' % (p["name"], p["platform"], p["runnable"]))
    out.append('export_filter="%s"\n' % p["export_filter"])
    if p["export_filter"] == "resources":
        out.append("export_files=PackedStringArray(%s)\n" % ", ".join('"%s"' % f for f in p["files"]))
    out.append('include_filter="%s"\nexclude_filter="%s"\nexport_path="%s"\n' % (p["include"], p["exclude"], p["path"]))
    out.append('encryption_include_filters=""\nencryption_exclude_filters=""\nseed=0\nencrypt_pck=false\nencrypt_directory=false\nscript_export_mode=2\n\n')
    out.append("[preset.%d.options]\n\n" % i)
    for k, v in p["options"].items():
        out.append("%s=%s\n" % (k, v))
    out.append("\n")
open(os.path.join(ROOT, "export_presets.cfg"), "w").write("".join(out))
print("wrote export_presets.cfg:", [p["name"] for p in presets])
