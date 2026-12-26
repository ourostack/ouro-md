# strip.py OUT IN... : stacks the window's part of each picture. diff A B : where two pictures differ.
import sys
from PIL import Image, ImageChops
if sys.argv[1] == "diff":
    a, b = (Image.open(x).convert("L").crop((0, 85, 1024, 705)) for x in sys.argv[2:4])
    d = ImageChops.difference(a, b).point(lambda v: 255 if v > 12 else 0)
    n = sum(1 for v in d.getdata() if v); box = d.getbbox()
    print(f"    just after stopping vs 5 s later: {n} pixels differ, x {box[0]}-{box[2]}, y {box[1]+85}-{box[3]+85}" if box else "    just after stopping vs 5 s later: no difference")
else:
    ims = [Image.open(x).convert("RGB").crop((0, 80, 1024, 430)) for x in sys.argv[2:]]
    o = Image.new("RGB", (1024, 356 * len(ims)), "red")
    for i, m in enumerate(ims): o.paste(m, (0, 356 * i))
    o.save(sys.argv[1])
