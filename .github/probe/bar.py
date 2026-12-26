# bar.py PICTURE X0 X1 : looks for a scroll bar's thumb between X0 and X1: a narrow upright block of one colour,
# at least 24 points tall, that is neither the background nor a line running the pane's whole height.
import sys
from PIL import Image, ImageDraw
TOP, END = 60, 704
def look(im, x0, x1):
    px = im.load(); cols = {}
    for x in range(x0, x1):
        col = [px[x, y] for y in range(TOP, END)]
        bg = max(set(col), key=col.count); best = (0, 0, None); s = 0
        for i in range(1, len(col) + 1):
            if i == len(col) or max(abs(p - q) for p, q in zip(col[i], col[i - 1])) > 3:
                far = max(abs(p - q) for p, q in zip(col[s], bg))
                if far > 10 and i - s > best[0]: best = (i - s, s + TOP, col[s])
                s = i
        if 24 <= best[0] < 0.8 * (END - TOP): cols[x] = best
    runs = []
    for x in sorted(cols):
        if runs and x - runs[-1][-1] <= 1 and abs(cols[x][1] - cols[runs[-1][-1]][1]) < 8: runs[-1].append(x)
        else: runs.append([x])
    out = []
    for r in runs:
        if 3 <= len(r) <= 18:
            m = cols[r[len(r) // 2]]; out.append(f"x {r[0]}-{r[-1]}, y {m[1]}-{m[1] + m[0]}, colour {m[2]}")
    return out
if sys.argv[1] == "check":
    for bg, bar in (((255, 255, 255), (190, 190, 190)), ((30, 32, 36), (90, 92, 98))):
        im = Image.new("RGB", (1024, 768), bg); assert look(im, 960, 1024) == []
        ImageDraw.Draw(im).rectangle((1010, 120, 1017, 260), fill=bar); got = look(im, 960, 1024); assert len(got) == 1, got
    print("bar finder: finds a drawn bar, and finds none on an empty page")
else:
    got = look(Image.open(sys.argv[1]).convert("RGB"), int(sys.argv[2]), int(sys.argv[3]))
    print("BAR " + "; ".join(got) if got else "no bar")
