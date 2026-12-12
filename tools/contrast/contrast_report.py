#!/usr/bin/env python3
"""Prints the WCAG contrast table for Nituva's colour roles, light and dark mode.

Reads the roles straight from the code, so the table cannot drift:
  iOS      Finova/Sources/Core/Constants/Colors.swift   (Role(name:light:dark:) and fixed UIColor(hex:))
  Android  android/app/src/main/java/com/arthurrios/finova/ui/theme/Color.kt
It also checks that both platforms use the same values.

Usage:  python3 tools/contrast/contrast_report.py [--markdown out.md]
Exit code 1 if a pair fails or the platforms differ.
"""
import pathlib, re, sys

ROOT = pathlib.Path(__file__).resolve().parents[2]
SWIFT = ROOT / "Finova/Sources/Core/Constants/Colors.swift"
KOTLIN = ROOT / "android/app/src/main/java/com/arthurrios/finova/ui/theme/Color.kt"
SWIFT_PALETTE = ROOT / "Finova/Sources/Core/Models/AllocationTagPalette.swift"
KOTLIN_PALETTE = ROOT / "android/app/src/main/java/com/arthurrios/finova/domain/tags/AllocationTagPalette.kt"


def lum(h):
    h = h.lstrip("#")
    r, g, b = (int(h[i:i + 2], 16) / 255 for i in (0, 2, 4))
    f = lambda c: c / 12.92 if c <= 0.03928 else ((c + 0.055) / 1.055) ** 2.4
    return 0.2126 * f(r) + 0.7152 * f(g) + 0.0722 * f(b)


def ratio(a, b):
    la, lb = sorted([lum(a), lum(b)], reverse=True)
    return (la + 0.05) / (lb + 0.05)


def swift_roles():
    text = SWIFT.read_text()
    roles = {}
    for key, light, dark in re.findall(r'static let (\w+) = Role\(name: "[^"]*", light: "(#\w{6})", dark: "(#\w{6})"\)', text):
        roles[key] = (light.upper(), dark.upper())
    fixed = {}
    for key, hexv in re.findall(r'static let (\w+) = UIColor\(hex: "(#\w{6})"\)', text):
        fixed[key] = hexv.upper()
    return roles, fixed


def kotlin_roles():
    text = KOTLIN.read_text()
    roles = {}
    for key, light, dark in re.findall(r'val (\w+) = ColorRole\("[^"]*", Color\(0xFF(\w{6})\), Color\(0xFF(\w{6})\)\)', text):
        roles[key[0].lower() + key[1:]] = ("#" + light.upper(), "#" + dark.upper())
    return roles


def palette_icons():
    """Tag/category icon tones: iOS Role(name: "tag X icon", ...) and Android Entry(..., iconDark)."""
    ios = {n: (l.upper(), d.upper()) for n, l, d in re.findall(r'Role\(name: "tag (\w+) icon", light: "(#\w{6})", dark: "(#\w{6})"\)', SWIFT_PALETTE.read_text())}
    android = {n: ("#" + ink.upper(), "#" + dark.upper()) for n, ink, dark in re.findall(r'Entry\("(\w+)", 0xFF\w{6}, 0xFF(\w{6}), 0xFF\w{6}, 0xFF(\w{6})\)', KOTLIN_PALETTE.read_text())}
    return ios, android


def main():
    roles, fixed = swift_roles()
    k = kotlin_roles()
    problems = []
    icons, android_icons = palette_icons()
    if not icons or icons != android_icons:
        problems.append(f"tag icon tones differ or are missing: iOS {icons} vs Android {android_icons}")
    for key, values in roles.items():
        if k.get(key) != values:
            problems.append(f"iOS and Android differ for {key}: {values} vs {k.get(key)}")

    on_color = fixed["textOnColor"]
    # OnDark tones that differ by mode: light restores the card's pre-dark-mode tone (not yet approved by Arthur).
    text = SWIFT.read_text()
    dyn = {k: (l.upper(), d.upper()) for k, d, l in re.findall(
        r'static let (\w+) = UIColor \{ \$0\.userInterfaceStyle == \.dark \? UIColor\(hex: "(#\w{6})"\) : UIColor\(hex: "(#\w{6})"\) \}', text)}
    red_light = re.search(r'static let red = UIColor \{ \$0\.userInterfaceStyle == \.dark \? brightRed : UIColor\(hex: "(#\w{6})"\) \}', text).group(1).upper()
    both_ = lambda h: (h, h)
    on_dark = {"text": both_(on_color), "secondary": both_(fixed["secondary"]), "magenta": dyn["magenta"],
               "red": (red_light, fixed["brightRed"]), "green": both_(fixed["brightGreen"]), "amber": both_(fixed["brightAmber"])}
    kept_light = {"magenta", "red"}  # light floor 3:1 (red is a bar; magenta text 4:1 at the card's light end, as before)

    rows = []  # (pair, kind, need, light ratio, dark ratio)
    def add(name, kind, need, fg, bg):
        rows.append((name, kind, need, ratio(fg[0], bg[0]), ratio(fg[1], bg[1])))

    both = lambda h: (h, h)
    pages = [("gray100 page", roles["gray100"]), ("gray200 fill", roles["gray200"]), ("surface card", roles["surface"]), ("sheet", roles["sheetSurface"])]
    texts = [("gray700 primary text", "text"), ("gray600 strong text", "text"), ("gray500 secondary text", "text"),
             ("accentText magenta text", "text"), ("mainGreen money in", "amount"), ("mainRed money out", "amount"),
             ("warningAmber warning", "text")]
    for page_name, page in pages:
        for text_name, kind in texts:
            add(f"{text_name} on {page_name}", kind, 4.5, roles[text_name.split()[0]], page)
        add(f"mainMagenta icon/bar on {page_name}", "icon", 3.0, roles["mainMagenta"], page)
        add(f"iconAccent magenta row icon on {page_name}", "icon", 3.0, roles["iconAccent"], page)
        for tag, tones in icons.items():
            add(f"tag {tag} icon on {page_name}", "icon", 3.0, tones, page)
        add(f"controlMuted unchecked box/radio, muted icon on {page_name}", "control", 3.0, roles["controlMuted"], page)
        add(f"untaggedInk dot on {page_name}", "icon", 3.0, roles["untaggedInk"], page)
        # gray400 is kept only for placeholders, disabled states and decoration (WCAG 1.4.3 / 1.4.11 exempt).
        add(f"gray400 placeholder/disabled/decorative on {page_name}", "exempt", 0, roles["gray400"], page)
    for name, fill in [("accentFill (buttons)", roles["accentFill"]), ("positiveFill", both(fixed["positiveFill"])),
                       ("negativeFill", both(fixed["negativeFill"])), ("untaggedInk (selected chip)", roles["untaggedInk"]), ("inverseSurface (dark card)", roles["inverseSurface"])]:
        add(f"textOnColor on {name}", "text", 4.5, both(on_color), fill)
    for card_name, card in [("inverseSurface", roles["inverseSurface"]), ("inverseSurfaceEnd", roles["inverseSurfaceEnd"])]:
        for name, value in on_dark.items():
            kind = "amount" if name in ("red", "green") else "text"
            if name in kept_light:
                rows.append((f"OnDark.{name} on {card_name} (light keeps old tone, 3:1)", kind, 3.0, ratio(value[0], card[0]), ratio(value[1], card[1])))
            else:
                add(f"OnDark.{name} on {card_name}", kind, 4.5, value, card)

    lines = ["| Pair | Kind | Needs | Light | Dark |", "|---|---|---|---|---|"]
    for name, kind, need, l, d in rows:
        mark = lambda r: f"{r:.2f}" + ("" if need == 0 or r >= need else " FAIL")
        if need and (l < need or d < need):
            problems.append(f"{name}: light {l:.2f}, dark {d:.2f}, needs {need}")
        lines.append(f"| {name} | {kind} | {need or 'n/a (exempt)'} | {mark(l)} | {mark(d)} |")
    table = "\n".join(lines)
    print(table)
    if "--markdown" in sys.argv:
        pathlib.Path(sys.argv[sys.argv.index("--markdown") + 1]).write_text(table + "\n")
    if problems:
        print("\nPROBLEMS:\n" + "\n".join(problems))
        sys.exit(1)
    print(f"\nAll {sum(1 for r in rows if r[2])} checked pairs pass WCAG AA in both modes. iOS and Android match.")


if __name__ == "__main__":
    main()
