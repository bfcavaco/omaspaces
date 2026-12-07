#!/usr/bin/env python3
"""Pretty-print `hyprctl -j monitors` read from stdin."""
import json, sys
for m in json.load(sys.stdin):
    print(f"  {m['name']:10} {m['width']}x{m['height']}@{m['refreshRate']:.3f} at {m['x']},{m['y']} "
          f"scale {m['scale']} workspace {m['activeWorkspace']['name']} disabled={m.get('disabled')}")
