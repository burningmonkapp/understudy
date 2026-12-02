#!/usr/bin/env python3
"""Understudy icon: two identical chunky drives side by side on black, an amber equals bar between
them and a green tick stamp: the copies match. Writes a 1024 px PNG. usage: make_icon.py OUT.png"""
import sys
from PIL import Image, ImageDraw

S = 1024
INK = (14, 13, 12, 255)
BONE = (233, 226, 211, 255)
AMBER = (242, 163, 58, 255)
GREEN = (111, 191, 115, 255)
RAISED = (38, 35, 32, 255)
BLACK = (0, 0, 0, 255)

img = Image.new("RGBA", (S, S), (0, 0, 0, 0))
d = ImageDraw.Draw(img)
m = 100
d.rounded_rectangle([m, m, S - m, S - m], radius=185, fill=INK)

def drive(x0, y0):
    w, h = 250, 380
    d.rounded_rectangle([x0 + 20, y0 + 20, x0 + w + 20, y0 + h + 20], radius=26, fill=BLACK)
    d.rounded_rectangle([x0, y0, x0 + w, y0 + h], radius=26, fill=BONE)
    for k in range(4):  # vents
        d.rectangle([x0 + 40, y0 + 50 + k * 34, x0 + w - 40, y0 + 64 + k * 34], fill=RAISED)
    d.rectangle([x0 + 40, y0 + h - 70, x0 + 90, y0 + h - 40], fill=AMBER)  # activity light

drive(170, 260)
drive(584, 260)
# equals bars
d.rectangle([450, 400, 574, 432], fill=AMBER)
d.rectangle([450, 470, 574, 502], fill=AMBER)
# clapper stripes along the bottom
y0, y1 = 720, 790
d.rectangle([170, y0, 854, y1], fill=BONE)
x = 150
while x < 870:
    d.polygon([(x, y1), (x + 35, y0), (x + 70, y0), (x + 35, y1)], fill=INK)
    x += 70
d.rectangle([150, y0, 170, y1], fill=INK)
d.rectangle([854, y0, 874, y1], fill=INK)
# tick
d.line([(392, 610), (470, 680), (632, 540)], fill=GREEN, width=46, joint="curve")
img.save(sys.argv[1])
