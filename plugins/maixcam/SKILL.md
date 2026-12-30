---
name: maixcam
description: Program the user's MaixCAM (Sipeed), a small AI camera with a screen, in MaixPy, run it, see its screen, install it as an app.
---

You write the program, run it on the camera and check the picture on its screen YOURSELF. The user copies nothing and picks no port.

## The way
1. `guide` first, in one call, with every class and method you are about to use: it is read from this very camera, in its own version, and it lists the models already on it. What you remember of MaixPy is often out of date.
2. `run` with the whole program in `code` and a short `name`. `note` says to the user, in their language, what this version does or changes. `check` says what to verify in the picture.
3. Compare the picture with what the user asked, point by point: a text cut off, a box in the wrong place, colours, an empty screen. Fix, run again. Say that it works only after seeing it work.
4. Once it works, offer to `install` it: it becomes an app on the camera's menu and works without this Mac.

## How a program is written
- Loop on `while not app.need_exit():`, never `while True`.
- Draw on an image, then `disp.show(img)`: what is not shown that way is seen by nobody, neither the user nor you.
- A new image is not blank, it holds what was in memory: start each picture with `img = image.Image(disp.width(), disp.height()); img.clear()`, or with the lens.
- The screen is `disp.width()` by `disp.height()` (640x480 on a MaixCAM 2).
- The built-in font has no accents: `image.load_font("sans", "/maixapp/share/font/sans.ttf", size=28)` then `image.set_default_font("sans")`. Measure a text with `image.string_size(text)` before placing it.
- numpy, cv2, PIL and flask are there too. A program writes files in its own folder or under /root.

A whole program that works, the objects the lens sees:

```python
from maix import camera, display, image, nn, app
det = nn.YOLO11(model="/root/models/yolo11n.mud")
cam = camera.Camera(det.input_width(), det.input_height(), det.input_format())
disp = display.Display()
while not app.need_exit():
    img = cam.read()
    for o in det.detect(img, conf_th=0.5, iou_th=0.45):
        img.draw_rect(o.x, o.y, o.w, o.h, color=image.COLOR_GREEN, thickness=2)
        img.draw_string(o.x, o.y + 4, det.labels[o.class_id], color=image.COLOR_GREEN, scale=1.5)
    disp.show(img)
```

## Never
Never ask for the Wi-Fi password and never put it in a program: the user joins a network on the camera itself, in its Settings. Never read the files where the camera keeps it.

An app already installed needs a new `install` only after its program changed.
