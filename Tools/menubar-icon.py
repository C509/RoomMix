#!/usr/bin/env python3
"""Иконка RoomMix в строке меню: «Кольца» из AppIcon.icon одним цветом (template).

Канвас 18x18 pt, центр (9, 9): слушатель, ближнее и дальнее кольца, три источника на тех же углах,
что в иконке приложения. В одном цвете источник слился бы с кольцом - в кольце под ним вырез
(дуги считаются здесь, руками их не поправить). Размеры - под строку меню, а не масштаб иконки.

    python3 Tools/menubar-icon.py > RoomMix/Assets.xcassets/MenuBarIcon.imageset/MenuBarIcon.svg
"""
import math

C = 9.0
LISTENER_R = 1.8
NEAR_R, FAR_R = 4.0, 6.6
STROKE = 1.2
SOURCE_R = 1.55
GAP = 0.55  # зазор между источником и кольцом
# (кольцо, угол в градусах; SVG: y вниз) - как sources.svg в AppIcon.icon
SOURCES = [(FAR_R, 225.0), (NEAR_R, -10.0), (FAR_R, 70.0)]


def point(r, deg):
    return C + r * math.cos(math.radians(deg)), C + r * math.sin(math.radians(deg))


def ring_arcs(r):
    """Дуги кольца радиуса r без вырезов под его источниками."""
    k = SOURCE_R + GAP
    cuts = []
    for ring, deg in SOURCES:
        if ring != r:
            continue
        # полуширина выреза: хорда до окружности радиуса k вокруг источника + круглый конец штриха
        half = math.degrees(math.acos(1 - k * k / (2 * r * r))) + math.degrees(math.asin(STROKE / 2 / r))
        cuts.append(((deg - half) % 360, (deg + half) % 360))
    cuts.sort()
    arcs = []
    for i, (_, end) in enumerate(cuts):
        nxt = cuts[(i + 1) % len(cuts)][0]
        stop = nxt if nxt > end else nxt + 360
        (x0, y0), (x1, y1) = point(r, end), point(r, stop)
        large = 1 if stop - end > 180 else 0
        arcs.append(f"M{x0:.3f} {y0:.3f}A{r} {r} 0 {large} 1 {x1:.3f} {y1:.3f}")
    return arcs


def main():
    lines = [
        f'<path d="{d}" fill="none" stroke="#000" stroke-width="{STROKE}" stroke-linecap="round"/>'
        for r in (NEAR_R, FAR_R) for d in ring_arcs(r)
    ]
    lines.append(f'<circle cx="{C}" cy="{C}" r="{LISTENER_R}" fill="#000"/>')
    for ring, deg in SOURCES:
        x, y = point(ring, deg)
        lines.append(f'<circle cx="{x:.3f}" cy="{y:.3f}" r="{SOURCE_R}" fill="#000"/>')
    body = "\n  ".join(lines)
    print(f'<svg xmlns="http://www.w3.org/2000/svg" width="18" height="18" viewBox="0 0 18 18">\n  {body}\n</svg>')


main()
