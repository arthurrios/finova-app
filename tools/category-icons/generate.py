#!/usr/bin/env python3
"""Writes the category and tag icons from tools/category-icons/icons.json.

For each row with a Lucide name it copies the Lucide outline icon, sets stroke-width to 1 (the
app's style; Lucide's default is 2) and writes:
  * the iOS asset   Finova/Resources/Assets.xcassets/LucideIcons/<asset>.imageset
  * the Android one android/app/src/main/res/drawable/ic_lucide_icon_<snake>.xml (paths only)
Then it writes the group tables for both platforms. Rows without a Lucide name are icons that
already ship; their files are never touched.

Lucide (ISC license) is not in the repo. Point the script at an unpacked lucide-static package:
  python3 tools/category-icons/generate.py /path/to/lucide-static/package
"""
import json
import os
import re
import sys
import xml.etree.ElementTree as ET

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
SOURCE = os.path.join(ROOT, "tools/category-icons/icons.json")
ASSETS = os.path.join(ROOT, "Finova/Resources/Assets.xcassets/LucideIcons")
DRAWABLES = os.path.join(ROOT, "android/app/src/main/res/drawable")
SWIFT_OUT = os.path.join(ROOT, "Finova/Sources/Core/Categories/CategoryIconLibrary+Data.swift")
KOTLIN_OUT = os.path.join(ROOT, "android/app/src/main/java/com/arthurrios/finova/ui/dashboard/CategoryIconData.kt")
SVG_NS = "{http://www.w3.org/2000/svg}"
STROKE_WIDTH = "1"


def snake(asset):
    """lucide_iconIceCream -> ic_lucide_icon_ice_cream (the existing Android naming)."""
    name = asset[len("lucide_icon"):]
    return "ic_lucide_icon_" + re.sub(r"(?<!^)(?=[A-Z])", "_", name).lower()


def num(value):
    text = f"{float(value):.4f}".rstrip("0").rstrip(".")
    return text if text not in ("-0", "") else "0"


def element_to_path(tag, a):
    """Android vectors draw paths only, so every Lucide shape becomes path data."""
    if tag == "path":
        return a["d"]
    if tag == "circle":
        cx, cy, r = (float(a[k]) for k in ("cx", "cy", "r"))
        return (f"M{num(cx - r)} {num(cy)}a{num(r)} {num(r)} 0 1 0 {num(2 * r)} 0"
                f"a{num(r)} {num(r)} 0 1 0 {num(-2 * r)} 0z")
    if tag == "ellipse":
        cx, cy, rx, ry = (float(a[k]) for k in ("cx", "cy", "rx", "ry"))
        return (f"M{num(cx - rx)} {num(cy)}a{num(rx)} {num(ry)} 0 1 0 {num(2 * rx)} 0"
                f"a{num(rx)} {num(ry)} 0 1 0 {num(-2 * rx)} 0z")
    if tag == "rect":
        x, y = float(a.get("x", 0)), float(a.get("y", 0))
        w, h = float(a["width"]), float(a["height"])
        rx = float(a.get("rx", a.get("ry", 0)))
        ry = float(a.get("ry", rx))
        rx, ry = min(rx, w / 2), min(ry, h / 2)
        if rx == 0:
            return f"M{num(x)} {num(y)}h{num(w)}v{num(h)}h{num(-w)}z"
        return (f"M{num(x + rx)} {num(y)}h{num(w - 2 * rx)}"
                f"a{num(rx)} {num(ry)} 0 0 1 {num(rx)} {num(ry)}v{num(h - 2 * ry)}"
                f"a{num(rx)} {num(ry)} 0 0 1 {num(-rx)} {num(ry)}h{num(-(w - 2 * rx))}"
                f"a{num(rx)} {num(ry)} 0 0 1 {num(-rx)} {num(-ry)}v{num(-(h - 2 * ry))}"
                f"a{num(rx)} {num(ry)} 0 0 1 {num(rx)} {num(-ry)}z")
    if tag == "line":
        return f"M{num(a['x1'])} {num(a['y1'])}L{num(a['x2'])} {num(a['y2'])}"
    if tag in ("polyline", "polygon"):
        points = re.split(r"[\s,]+", a["points"].strip())
        pairs = [f"{num(points[i])} {num(points[i + 1])}" for i in range(0, len(points), 2)]
        return "M" + "L".join(pairs) + ("z" if tag == "polygon" else "")
    raise ValueError(f"unsupported SVG element: {tag}")


def read_lucide(package, name):
    path = os.path.join(package, "icons", name + ".svg")
    root = ET.parse(path).getroot()
    elements = []
    for child in root:
        tag = child.tag.replace(SVG_NS, "")
        elements.append((tag, dict(child.attrib)))
    return elements


def write_ios(asset, lucide, elements):
    folder = os.path.join(ASSETS, asset + ".imageset")
    os.makedirs(folder, exist_ok=True)
    for old in os.listdir(folder):  # an icon redrawn from Lucide drops its old images
        if old != "Contents.json" and old != asset + ".svg":
            os.remove(os.path.join(folder, old))
    body = "".join(
        "<" + tag + "".join(f' {k}="{v}"' for k, v in attrs.items()) + "/>" for tag, attrs in elements)
    svg = ('<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24" '
           f'fill="none" stroke="currentColor" stroke-width="{STROKE_WIDTH}" stroke-linecap="round" '
           f'stroke-linejoin="round" class="lucide lucide-{lucide}-icon lucide-{lucide}">{body}</svg>\n')
    with open(os.path.join(folder, asset + ".svg"), "w") as handle:
        handle.write(svg)
    contents = {
        "images": [{"filename": asset + ".svg", "idiom": "universal"}],
        "info": {"author": "xcode", "version": 1},
        "properties": {"template-rendering-intent": "template"},
    }
    with open(os.path.join(folder, "Contents.json"), "w") as handle:
        handle.write(json.dumps(contents, indent=2).replace('": ', '" : ') + "\n")


def write_android(asset, lucide, elements):
    lines = [
        '<?xml version="1.0" encoding="utf-8"?>',
        f"<!-- Lucide \"{lucide}\" (ISC license), stroke 1. Generated by tools/category-icons/generate.py. -->",
        '<vector xmlns:android="http://schemas.android.com/apk/res/android"',
        '    android:width="24dp"',
        '    android:height="24dp"',
        '    android:viewportWidth="24"',
        '    android:viewportHeight="24">',
    ]
    for tag, attrs in elements:
        lines.append("    <path")
        lines.append(f'        android:pathData="{element_to_path(tag, attrs)}"')
        if attrs.get("fill") == "currentColor":
            lines.append('        android:fillColor="#FF000000"')
        lines += [
            '        android:strokeColor="#FF000000"',
            f'        android:strokeWidth="{STROKE_WIDTH}"',
            '        android:strokeLineCap="round"',
            '        android:strokeLineJoin="round" />',
        ]
    lines.append("</vector>")
    res = os.path.dirname(DRAWABLES)
    for folder in os.listdir(res):  # an icon redrawn from Lucide drops its old bitmaps
        old = os.path.join(res, folder, snake(asset) + ".png")
        if folder.startswith("drawable") and os.path.exists(old):
            os.remove(old)
    with open(os.path.join(DRAWABLES, snake(asset) + ".xml"), "w") as handle:
        handle.write("\n".join(lines) + "\n")


def quoted(text):
    return json.dumps(text, ensure_ascii=False)


def write_swift(groups):
    lines = [
        "// Generated by tools/category-icons/generate.py from tools/category-icons/icons.json.",
        "// Do not edit: change the JSON and run the script.",
        "",
        "extension CategoryIconLibrary {",
        "    static let groups: [Group] = [",
    ]
    for group in groups:
        lines.append(f"        Group(id: {quoted(group['id'])}, icons: [")
        for asset, _, english, portuguese in group["icons"]:
            lines.append(f"            Icon(asset: {quoted(asset)}, keywords: {quoted(english + ' ' + portuguese)}),")
        lines.append("        ]),")
    lines += ["    ]", "}", ""]
    with open(SWIFT_OUT, "w") as handle:
        handle.write("\n".join(lines))


def write_kotlin(groups):
    lines = [
        "// Generated by tools/category-icons/generate.py from tools/category-icons/icons.json.",
        "// Do not edit: change the JSON and run the script.",
        "package com.arthurrios.finova.ui.dashboard",
        "",
        "import com.arthurrios.finova.R",
        "",
        "/** The category icons in picker order, grouped like iOS, keyed by the iOS asset name. */",
        "internal val categoryIconGroups: List<CategoryIconGroup> = listOf(",
    ]
    for group in groups:
        lines.append(f"    CategoryIconGroup(\"{group['id']}\", R.string.icons_group_{group['id']}, listOf(")
        for asset, _, english, portuguese in group["icons"]:
            lines.append(f"        CategoryIcon(\"{asset}\", R.drawable.{snake(asset)}, "
                         f"{quoted(english + ' ' + portuguese)}),")
        lines.append("    )),")
    lines += [")", ""]
    with open(KOTLIN_OUT, "w") as handle:
        handle.write("\n".join(lines))


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    package = sys.argv[1]
    with open(SOURCE) as handle:
        groups = json.load(handle)["groups"]
    errors, seen = [], set()
    for group in groups:
        for asset, lucide, _, _ in group["icons"]:
            if asset in seen:
                errors.append(f"listed twice: {asset}")
            seen.add(asset)
            existing = os.path.isdir(os.path.join(ASSETS, asset + ".imageset"))
            if lucide is None and not existing:
                errors.append(f"no Lucide name and no existing asset: {asset}")
            res = os.path.dirname(DRAWABLES)
            if lucide is None and not any(
                    os.path.exists(os.path.join(res, folder, snake(asset) + ext))
                    for folder in os.listdir(res) if folder.startswith("drawable")
                    for ext in (".xml", ".png")):
                errors.append(f"no Android drawable for existing asset: {asset}")
    if errors:
        sys.exit("\n".join(errors))
    added = 0
    for group in groups:
        for asset, lucide, _, _ in group["icons"]:
            if lucide is None:
                continue
            elements = read_lucide(package, lucide)
            write_ios(asset, lucide, elements)
            write_android(asset, lucide, elements)
            added += 1
    write_swift(groups)
    write_kotlin(groups)
    total = sum(len(group["icons"]) for group in groups)
    print(f"{total} icons in {len(groups)} groups ({added} from Lucide)")


if __name__ == "__main__":
    main()
